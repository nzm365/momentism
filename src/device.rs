//! ヘッドホンとの通信を受け持つワーカースレッド。
//!
//! ペアリング済みの機器から GAIA サービスを探して RFCOMM でつなぎ、状態を読み取って
//! `update` に渡す。受信待ちとコマンド待ちは 1 本のチャンネルにまとめてあり、
//! 何も起きていない間は CPU を使わない。

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

use windows::core::{Result as WinResult, GUID};
use windows::Devices::Bluetooth::Rfcomm::{RfcommDeviceService, RfcommServiceId};
use windows::Devices::Bluetooth::{BluetoothCacheMode, BluetoothConnectionStatus, BluetoothDevice};
use windows::Devices::Enumeration::DeviceInformation;
use windows::Networking::Sockets::{SocketProtectionLevel, StreamSocket};
use windows::Storage::Streams::{DataReader, DataWriter, IInputStream, InputStreamOptions};
use windows::Win32::System::WinRT::{RoInitialize, RO_INIT_MULTITHREADED};

use crate::gaia::{self, Frame, Kind, Parser};

/// GAIA の RFCOMM サービス。iAP2 など他のチャンネルには絶対に送らない。
const GAIA_SERVICE: GUID = GUID::from_u128(0xa2129ff3_081b_4c45_8afe_469d9c4842ec);

const POLL_INTERVAL: Duration = Duration::from_secs(120);
const RETRY_INTERVAL: Duration = Duration::from_secs(15);
/// つないだ相手が機種名を答えるまで待つ時間。
const VERIFY_TIMEOUT: Duration = Duration::from_secs(5);

// 読み取りコマンド。応答・通知は種別ビットを落とすとこの ID に一致する。
const GET_BATTERY: u16 = 0x0603;
const GET_FIRMWARE: u16 = 0x1201;
const GET_MODEL: u16 = 0x1206;
const GET_CODEC: u16 = 0x0800;
const GET_SAMPLE_RATE: u16 = 0x081A;
const GET_MODES: u16 = 0x1A01;
const SET_MODE: u16 = 0x1A00;
const GET_TRANSPARENCY: u16 = 0x1A03;
const SET_TRANSPARENCY: u16 = 0x1A02;
const GET_AUTO_OFF: u16 = 0x0601;
/// `[0, 秒:u16]`。0 秒は「切らない」。
const SET_AUTO_OFF: u16 = 0x0600;
/// 公式アプリと同じく、切らない / 15 分 / 30 分 / 60 分だけを送る。
pub const AUTO_OFF_CHOICES: [u16; 4] = [0, 900, 1800, 3600];
/// 応答は `[状態]`。1 が充電中。
const GET_CHARGING: u16 = 0x0602;
/// 操作音と音声ガイダンス: 0 = なし、1 = 操作音のみ、2 = 操作音と音声。
const GET_PROMPT_MODE: u16 = 0x0802;
const SET_PROMPT_MODE: u16 = 0x0801;
pub const PROMPT_MODE_MAX: u8 = 2;
/// 通話中に自分の声や周囲の音を聞こえるようにする強さ（サイドトーン）。0〜5。
const GET_SIDETONE: u16 = 0x0806;
const SET_SIDETONE: u16 = 0x0805;
pub const SIDETONE_MAX: u8 = 5;
const REGISTER_NOTIFICATION: u16 = 0x0007;
const GET_EQ_CONFIG: u16 = 0x1000;
const SET_EQ_BAND: u16 = 0x1001;
/// 応答は 1 バンド分、通知は全バンド分のゲインを運ぶ。
const GET_EQ_BAND: u16 = 0x1002;
const GET_EQ_FREQUENCIES: u16 = 0x100B;

/// オン/オフだけの設定。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Toggle {
    Anc,
    Transparency,
    BassBoost,
    OnHead,
    SmartPause,
    AutoAnswer,
    ComfortCall,
    SpatialAudio,
    HeadTracking,
    TouchLock,
    BatteryProtection,
}

impl Toggle {
    const ALL: [Toggle; 11] = [
        Toggle::Anc, Toggle::Transparency, Toggle::BassBoost, Toggle::OnHead, Toggle::SmartPause, Toggle::AutoAnswer, Toggle::ComfortCall, Toggle::SpatialAudio,
        Toggle::HeadTracking,
        Toggle::TouchLock,
        Toggle::BatteryProtection,
    ];

    /// (読み取り ID, 書き込み ID)
    fn ids(self) -> (u16, u16) {
        match self {
            Toggle::Anc => (0x1A05, 0x1A04),
            Toggle::Transparency => (0x1805, 0x1804),
            Toggle::BassBoost => (0x1009, 0x1008),
            Toggle::OnHead => (0x0401, 0x0400),
            Toggle::SmartPause => (0x080D, 0x080C),
            Toggle::AutoAnswer => (0x080B, 0x080A),
            Toggle::ComfortCall => (0x0815, 0x0814),
            // 2026-12-04 に実機で確認: 0x3604 [1] に受理応答が返り、通知 0x3685 [1] が届く
            Toggle::SpatialAudio => (0x3605, 0x3604),
            // 以下 3 つの番号は Ariazonaa/momentum-control（MIT）のコマンド表による
            Toggle::HeadTracking => (0x3603, 0x3602),
            Toggle::TouchLock => (0x1607, 0x1606),
            Toggle::BatteryProtection => (0x060B, 0x060A),
        }
    }
}

/// 接続の進み具合。文言は画面側で言語に合わせて付ける。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Status {
    #[default]
    Connecting,
    Connected,
    /// つながっていたが切れた。再接続を待っている
    Disconnected,
    /// ペアリング済みの機器が見つからない
    NotPaired,
    /// 機器はあるが、つながらない
    Unreachable,
    /// 利用者が切断した。「接続」と言われるまでつなぎに行かない
    Paused,
}

/// 画面に出す状態。`None` は「まだ読めていない、またはこの機種が応答しない」。
#[derive(Debug, Clone, Default, PartialEq)]
pub struct State {
    pub connected: bool,
    pub status: Status,
    pub name: String,
    /// 接続している機器の Bluetooth アドレス
    pub address: Option<u64>,
    pub model: String,
    pub firmware: String,
    pub battery: Option<u8>,
    pub codec: Option<u8>,
    pub sample_rate_hz: Option<u32>,
    pub toggles: [Option<bool>; 11],
    /// ノイズコントロールのモード 1〜3 の状態値（添字 0 は未使用）
    pub modes: [Option<u8>; 4],
    pub transparency: Option<u8>,
    pub auto_off_seconds: Option<u16>,
    pub charging: Option<bool>,
    pub prompt_mode: Option<u8>,
    pub sidetone: Option<u8>,
    /// イコライザーの各バンドのゲイン（0.1 dB 単位）。空なら未取得。
    pub eq_gains: Vec<i8>,
    /// ゲインの下限と上限（0.1 dB 単位）
    pub eq_range: Option<(i8, i8)>,
    /// 各バンドの中心周波数（Hz）
    pub eq_frequencies: Vec<u16>,
}

impl State {
    pub fn toggle(&self, t: Toggle) -> Option<bool> {
        self.toggles[t as usize]
    }
}

#[derive(Debug, Clone)]
pub enum Command {
    SetToggle(Toggle, bool),
    SetMode(u8, bool),
    SetTransparency(u8),
    /// 自動電源オフまでの秒数（`AUTO_OFF_CHOICES` のどれか）
    SetAutoOff(u16),
    SetPromptMode(u8),
    SetSidetone(u8),
    /// バンド番号と、0.1 dB 単位のゲイン
    SetEqBand(u8, i8),
    /// 全バンドをまとめて設定する（プリセット用）
    SetEq(Vec<i8>),
    /// 切断して、`Connect` が来るまでつなぎ直さない
    Disconnect,
    Connect,
    Refresh,
    Quit,
}

pub enum Msg {
    Cmd(Command),
    Data(u64, Vec<u8>),
    Closed(u64),
}

/// `start_paused` が真なら、`Command::Connect` が来るまでつながない。
pub fn spawn(start_paused: bool, update: impl Fn(State) + Send + 'static) -> Sender<Msg> {
    let (tx, rx) = mpsc::channel();
    let worker_tx = tx.clone();
    thread::Builder::new()
        .name("device".into())
        .spawn(move || run(worker_tx, rx, start_paused, update))
        .expect("spawn device thread");
    tx
}

fn run(tx: Sender<Msg>, rx: Receiver<Msg>, start_paused: bool, update: impl Fn(State)) {
    unsafe {
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
    }
    let mut paused = start_paused;
    let mut session_id = 0u64;
    loop {
        if paused {
            // 切断中。つなぎに行かず、「接続」を待つ
            update(State { status: Status::Paused, ..State::default() });
            loop {
                match rx.recv() {
                    Ok(Msg::Cmd(Command::Connect)) => break,
                    Ok(Msg::Cmd(Command::Quit)) | Err(_) => return,
                    Ok(_) => {}
                }
            }
            paused = false;
        }
        session_id += 1;
        let mut state = State::default();
        update(state.clone());

        match Session::open(&tx, session_id) {
            Ok(Some((name, session))) => {
                state.connected = true;
                state.name = name;
                state.address = Some(session.address);
                state.status = Status::Connected;
                update(state.clone());
                let exit = serve(&session, &rx, session_id, &mut state, &update);
                session.close();
                match exit {
                    Exit::Quit => return,
                    Exit::Paused => {
                        paused = true;
                        continue;
                    }
                    Exit::Lost => {}
                }
                state = State { status: Status::Disconnected, ..State::default() };
            }
            Ok(None) => state.status = Status::NotPaired,
            Err(e) => {
                log(&format!("connect failed: {e}"));
                state.status = Status::Unreachable;
            }
        }
        update(state);

        // 次の接続試行まで待つ。「更新」が来たらすぐ試す。
        let deadline = Instant::now() + RETRY_INTERVAL;
        loop {
            match rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                Ok(Msg::Cmd(Command::Quit)) | Err(RecvTimeoutError::Disconnected) => return,
                Ok(Msg::Cmd(Command::Refresh)) | Err(RecvTimeoutError::Timeout) => break,
                Ok(Msg::Cmd(Command::Disconnect)) => {
                    paused = true;
                    break;
                }
                Ok(_) => {}
            }
        }
    }
}

#[derive(PartialEq)]
enum Exit {
    Lost,
    Quit,
    /// 利用者が切断した
    Paused,
}

fn serve(session: &Session, rx: &Receiver<Msg>, id: u64, state: &mut State, update: &impl Fn(State)) -> Exit {
    // 同じ GAIA サービスを持つ別メーカーの機器かもしれないので、まず機種名だけを尋ねる。
    // Sennheiser の応答が返るまで、設定の読み書きは送らない。
    if session.send(GET_MODEL, &[]).is_err() {
        return Exit::Lost;
    }
    let mut verified = false;
    let mut parser = Parser::default();
    loop {
        match rx.recv_timeout(if verified { POLL_INTERVAL } else { VERIFY_TIMEOUT }) {
            Ok(Msg::Data(sid, bytes)) if sid == id => {
                let before = state.clone();
                for frame in parser.push(&bytes) {
                    log(&format!("<< {:04X} {:02X?}", frame.command, frame.payload));
                    if !verified {
                        if !is_model_response(&frame) {
                            continue;
                        }
                        verified = true;
                        if session.query_all().is_err() {
                            return Exit::Lost;
                        }
                    }
                    if let Some(follow_up) = handle_frame(&frame, state) {
                        if session.send(follow_up, get_payload(follow_up)).is_err() {
                            return Exit::Lost;
                        }
                    }
                }
                if *state != before {
                    update(state.clone());
                }
            }
            Ok(Msg::Closed(sid)) if sid == id => return Exit::Lost,
            Ok(Msg::Data(..)) | Ok(Msg::Closed(_)) => {} // 前の接続の残り
            Ok(Msg::Cmd(Command::Quit)) | Err(RecvTimeoutError::Disconnected) => return Exit::Quit,
            Ok(Msg::Cmd(Command::Disconnect)) => return Exit::Paused,
            Ok(Msg::Cmd(_)) if !verified => {} // 機種が確かめられるまでは何も送らない
            Ok(Msg::Cmd(cmd)) => {
                let sent = match cmd {
                    Command::SetToggle(t, on) => session.send(t.ids().1, &[u8::from(on)]),
                    Command::SetMode(mode, on) => session.send(SET_MODE, &[mode, u8::from(on)]),
                    Command::SetTransparency(level) => session.send(SET_TRANSPARENCY, &[level.min(100)]),
                    Command::SetAutoOff(seconds) if AUTO_OFF_CHOICES.contains(&seconds) => {
                        let [hi, lo] = seconds.to_be_bytes();
                        session.send(SET_AUTO_OFF, &[0, hi, lo])
                    }
                    Command::SetAutoOff(_) => Ok(()),
                    Command::SetPromptMode(mode) => session.send(SET_PROMPT_MODE, &[mode.min(PROMPT_MODE_MAX)]),
                    Command::SetSidetone(level) => session.send(SET_SIDETONE, &[level.min(SIDETONE_MAX)]),
                    Command::SetEqBand(band, gain) => match eq_write(state, band, gain) {
                        Some(payload) => session.send(SET_EQ_BAND, &payload),
                        None => Ok(()),
                    },
                    Command::SetEq(gains) => gains.iter().enumerate().try_for_each(|(band, &gain)| match eq_write(state, band as u8, gain) {
                        Some(payload) => session.send(SET_EQ_BAND, &payload),
                        None => Ok(()),
                    }),
                    Command::Refresh => session.query_all(),
                    Command::Connect | Command::Disconnect => Ok(()),
                    Command::Quit => unreachable!(),
                };
                if sent.is_err() {
                    return Exit::Lost;
                }
            }
            Err(RecvTimeoutError::Timeout) if !verified => {
                log("no model response; not a supported device");
                return Exit::Lost;
            }
            Err(RecvTimeoutError::Timeout) => {
                // 通知が来ない項目だけ定期的に読み直す
                if [GET_BATTERY, GET_CHARGING, GET_CODEC, GET_SAMPLE_RATE].iter().any(|&get| session.send(get, &[]).is_err()) {
                    return Exit::Lost;
                }
            }
        }
    }
}

/// 読み取りコマンドに付ける引数。自動電源オフだけ、タイマー番号 0 を付ける。
fn get_payload(get: u16) -> &'static [u8] {
    if get == GET_AUTO_OFF { &[0] } else { &[] }
}

/// 機種名の問い合わせに Sennheiser として正常に答えたフレームかどうか。
fn is_model_response(frame: &Frame) -> bool {
    frame.vendor == gaia::VENDOR_SENNHEISER && frame.base() == GET_MODEL && frame.kind() == Kind::Response
}

/// イコライザーの書き込み内容 `[バンド, ゲイン]`。ゲインは機器が答えた範囲に丸める。
/// 範囲やバンド数をまだ読めていない、またはバンド番号が範囲外なら送らない。
fn eq_write(state: &State, band: u8, gain: i8) -> Option<[u8; 2]> {
    let (min, max) = state.eq_range.filter(|(min, max)| min <= max)?;
    (usize::from(band) < state.eq_gains.len()).then(|| [band, gain.clamp(min, max) as u8])
}

/// 受信フレームを状態に反映する。書き込みが受理されたときは、確認のために送る読み取り ID を返す。
fn handle_frame(frame: &Frame, state: &mut State) -> Option<u16> {
    if frame.vendor != gaia::VENDOR_SENNHEISER {
        return None;
    }
    let base = frame.base();
    let p = frame.payload.as_slice();
    let ok = matches!(frame.kind(), Kind::Response | Kind::Notification);

    for t in Toggle::ALL {
        let (get, set) = t.ids();
        if base == get {
            state.toggles[t as usize] = if ok { p.first().map(|&v| v != 0) } else { None };
            return None;
        }
        if base == set {
            return (frame.kind() == Kind::Response).then_some(get);
        }
    }

    match base {
        GET_BATTERY => state.battery = if ok { p.first().copied().filter(|&v| v <= 100) } else { None },
        GET_CODEC => state.codec = if ok { p.first().copied() } else { None },
        GET_SAMPLE_RATE => {
            state.sample_rate_hz = (ok && p.len() == 4).then(|| u32::from_be_bytes([p[0], p[1], p[2], p[3]])).filter(|&hz| hz > 0);
        }
        GET_MODEL if ok => {
            state.model = String::from_utf8_lossy(p).trim_end_matches('\0').to_string();
        }
        GET_FIRMWARE if ok && p.len() >= 6 => {
            let part = |i: usize| u16::from_be_bytes([p[i], p[i + 1]]);
            state.firmware = format!("{}.{}.{}", part(0), part(2), part(4));
        }
        GET_MODES => {
            state.modes = [None; 4];
            if ok {
                for pair in p.chunks_exact(2) {
                    if let Some(slot) = state.modes.get_mut(pair[0] as usize) {
                        *slot = Some(pair[1]);
                    }
                }
            }
        }
        SET_MODE if frame.kind() == Kind::Response => return Some(GET_MODES),
        GET_TRANSPARENCY => state.transparency = if ok { p.first().copied() } else { None },
        SET_TRANSPARENCY if frame.kind() == Kind::Response => return Some(GET_TRANSPARENCY),
        GET_EQ_CONFIG if ok && p.len() >= 3 => state.eq_range = Some((p[1] as i8, p[2] as i8)),
        GET_EQ_BAND if frame.kind() == Kind::Notification => state.eq_gains = p.iter().map(|&g| g as i8).collect(),
        GET_EQ_FREQUENCIES if ok => {
            state.eq_frequencies = p.chunks_exact(3).map(|c| u16::from_be_bytes([c[1], c[2]])).collect();
        }
        SET_AUTO_OFF if frame.kind() == Kind::Response => return Some(GET_AUTO_OFF),
        GET_CHARGING => state.charging = if ok { p.first().map(|&v| v == 1) } else { None },
        GET_PROMPT_MODE => state.prompt_mode = if ok { p.first().copied().filter(|&v| v <= PROMPT_MODE_MAX) } else { None },
        SET_PROMPT_MODE if frame.kind() == Kind::Response => return Some(GET_PROMPT_MODE),
        GET_SIDETONE => state.sidetone = if ok { p.first().copied().filter(|&v| v <= SIDETONE_MAX) } else { None },
        SET_SIDETONE if frame.kind() == Kind::Response => return Some(GET_SIDETONE),
        GET_AUTO_OFF => {
            state.auto_off_seconds = (ok && p.len() >= 3).then(|| u16::from_be_bytes([p[1], p[2]]));
        }
        _ => {}
    }
    None
}

struct Session {
    socket: StreamSocket,
    writer: DataWriter,
    address: u64,
}

impl Session {
    /// GAIA サービスを持つペアリング済み機器を探してつなぐ。見つからなければ `None`。
    fn open(tx: &Sender<Msg>, id: u64) -> WinResult<Option<(String, Session)>> {
        let Some((name, address, service)) = find_service()? else {
            return Ok(None);
        };
        let socket = StreamSocket::new()?;
        socket
            .ConnectWithProtectionLevelAsync(
                &service.ConnectionHostName()?,
                &service.ConnectionServiceName()?,
                SocketProtectionLevel::BluetoothEncryptionAllowNullAuthentication,
            )?
            .get()?;
        let writer = DataWriter::CreateDataWriter(&socket.OutputStream()?)?;

        let reader_socket = socket.clone();
        let tx = tx.clone();
        thread::Builder::new()
            .name("device-reader".into())
            .spawn(move || {
                unsafe {
                    let _ = RoInitialize(RO_INIT_MULTITHREADED);
                }
                let _ = reader_socket.InputStream().and_then(|input| read_loop(&input, &tx, id));
                let _ = tx.send(Msg::Closed(id));
            })
            .expect("spawn reader thread");

        log(&format!("connected to {name}"));
        Ok(Some((name, Session { socket, writer, address })))
    }

    fn send(&self, command: u16, payload: &[u8]) -> WinResult<()> {
        log(&format!(">> {command:04X} {payload:02X?}"));
        self.writer.WriteBytes(&gaia::encode(command, payload))?;
        self.writer.StoreAsync()?.get()?;
        Ok(())
    }

    fn query_all(&self) -> WinResult<()> {
        // 変更通知の購読: バッテリー 3、音声全般 4、EQ 8、タッチ操作 11、外音取り込み 12、ANC 13、空間オーディオ 27
        // 環境変数 `MOMENTUM_PROBE` があるときは、未知の機能を調べるために 0〜31 のすべてを購読する（調査用）。
        // 対応していない番号にはエラーが返るだけで、設定は何も変わらない。
        let features: Vec<u8> = if std::env::var_os("MOMENTUM_PROBE").is_some() { (0..32).collect() } else { vec![3, 4, 8, 11, 12, 13, 27] };
        for feature in features {
            self.send(REGISTER_NOTIFICATION, &[feature])?;
        }
        for get in [GET_MODEL, GET_FIRMWARE, GET_BATTERY, GET_CHARGING, GET_CODEC, GET_SAMPLE_RATE, GET_PROMPT_MODE, GET_SIDETONE, GET_MODES, GET_TRANSPARENCY] {
            self.send(get, &[])?;
        }
        for t in Toggle::ALL {
            self.send(t.ids().0, &[])?;
        }
        self.send(GET_EQ_CONFIG, &[])?;
        self.send(GET_AUTO_OFF, &[0])
    }

    fn close(&self) {
        let _ = self.socket.Close();
    }
}

fn read_loop(input: &IInputStream, tx: &Sender<Msg>, id: u64) -> WinResult<()> {
    let reader = DataReader::CreateDataReader(input)?;
    reader.SetInputStreamOptions(InputStreamOptions::Partial)?;
    loop {
        let n = reader.LoadAsync(512)?.get()? as usize;
        if n == 0 {
            return Ok(());
        }
        let mut buf = vec![0u8; n];
        reader.ReadBytes(&mut buf)?;
        if tx.send(Msg::Data(id, buf)).is_err() {
            return Ok(());
        }
    }
}

fn find_service() -> WinResult<Option<(String, u64, RfcommDeviceService)>> {
    let selector = BluetoothDevice::GetDeviceSelectorFromPairingState(true)?;
    let paired = DeviceInformation::FindAllAsyncAqsFilter(&selector)?.get()?;
    let service_id = RfcommServiceId::FromUuid(GAIA_SERVICE)?;

    let mut devices = Vec::new();
    for info in &paired {
        if let Ok(device) = BluetoothDevice::FromIdAsync(&info.Id()?)?.get() {
            devices.push(device);
        }
    }
    // まずキャッシュ済みの情報だけで探す（他のヘッドホンを起こさない）。
    // 見つからなければ、いま接続中の機器に限って問い合わせ直す。
    for cache in [BluetoothCacheMode::Cached, BluetoothCacheMode::Uncached] {
        for device in &devices {
            if cache == BluetoothCacheMode::Uncached && device.ConnectionStatus()? != BluetoothConnectionStatus::Connected {
                continue;
            }
            let Ok(result) = device.GetRfcommServicesForIdWithCacheModeAsync(&service_id, cache)?.get() else {
                continue;
            };
            let services = result.Services()?;
            if services.Size()? > 0 {
                return Ok(Some((device.Name()?.to_string(), device.BluetoothAddress()?, services.GetAt(0)?)));
            }
        }
    }
    Ok(None)
}

/// 環境変数 `MOMENTUM_LOG` にファイルパスを入れると、送受信を追記する（調査用）。
fn log(line: &str) {
    static LOG: OnceLock<Option<Mutex<File>>> = OnceLock::new();
    static START: OnceLock<Instant> = OnceLock::new();
    let elapsed = START.get_or_init(Instant::now).elapsed().as_secs_f32();
    let file = LOG.get_or_init(|| {
        let path = std::env::var_os("MOMENTUM_LOG")?;
        OpenOptions::new().create(true).append(true).open(path).ok().map(Mutex::new)
    });
    if let Some(file) = file {
        if let Ok(mut f) = file.lock() {
            let _ = writeln!(f, "{elapsed:8.2} {line}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(command: u16, payload: &[u8]) -> Frame {
        Frame { vendor: gaia::VENDOR_SENNHEISER, command, payload: payload.to_vec() }
    }

    #[test]
    fn applies_observed_responses() {
        let mut s = State::default();
        // 2026-11-30 に実機（M5AEBT, FW 6.21.5）で観測した応答
        handle_frame(&frame(0x0703, &[0x64]), &mut s);
        handle_frame(&frame(0x1301, &[0, 6, 0, 21, 0, 5]), &mut s);
        handle_frame(&frame(0x1306, b"M5AEBT White\0"), &mut s);
        handle_frame(&frame(0x0900, &[0x0B]), &mut s);
        handle_frame(&frame(0x1B01, &[1, 0, 3, 0, 2, 0]), &mut s);
        handle_frame(&frame(0x1B05, &[1]), &mut s);
        assert_eq!(s.battery, Some(100));
        assert_eq!(s.firmware, "6.21.5");
        assert_eq!(s.model, "M5AEBT White");
        assert_eq!(s.codec, Some(0x0B));
        assert_eq!(s.modes, [None, Some(0), Some(0), Some(0)]);
        assert_eq!(s.toggle(Toggle::Anc), Some(true));

        // 通知として届いたサンプルレート（96 kHz）と、自動電源オフ（900 秒 = 15 分）
        handle_frame(&frame(0x089A, &[0x00, 0x01, 0x77, 0x00]), &mut s);
        handle_frame(&frame(0x0701, &[0x00, 0x03, 0x84]), &mut s);
        handle_frame(&frame(0x1885, &[1]), &mut s);
        assert_eq!(s.sample_rate_hz, Some(96_000));
        assert_eq!(s.auto_off_seconds, Some(900));
        assert_eq!(s.toggle(Toggle::Transparency), Some(true));
    }

    #[test]
    fn applies_observed_equalizer_frames() {
        let mut s = State::default();
        // 8 バンド、-6.0〜+6.0 dB
        handle_frame(&frame(0x1100, &[0x08, 0xC4, 0x3C, 0x00, 0x00]), &mut s);
        // 最低域を +1.0 dB にした直後の通知
        handle_frame(&frame(0x1082, &[0x0A, 0, 0, 0, 0, 0, 0, 0]), &mut s);
        handle_frame(&frame(0x108B, &[0, 0x00, 0x5A, 1, 0x01, 0x45, 2, 0x05, 0xDC, 3, 0x09, 0xC4, 4, 0x11, 0x94, 5, 0x1F, 0x40, 6, 0x32, 0xC8, 7, 0x3E, 0x80]), &mut s);
        assert_eq!(s.eq_range, Some((-60, 60)));
        assert_eq!(s.eq_gains, [10, 0, 0, 0, 0, 0, 0, 0]);
        assert_eq!(s.eq_frequencies, [90, 325, 1500, 2500, 4500, 8000, 13000, 16000]);

        // 1 バンドだけの読み取り応答は、全体の値を上書きしない
        handle_frame(&frame(0x1102, &[0x00]), &mut s);
        assert_eq!(s.eq_gains.len(), 8);
    }

    #[test]
    fn set_ack_requests_reread_and_notification_updates() {
        let mut s = State::default();
        assert_eq!(handle_frame(&frame(0x1108, &[]), &mut s), Some(0x1009));
        assert_eq!(handle_frame(&frame(0x1089, &[1]), &mut s), None);
        assert_eq!(s.toggle(Toggle::BassBoost), Some(true));
    }

    #[test]
    fn eq_write_clamps_to_the_device_range_and_rejects_unknown_bands() {
        let mut s = State::default();
        assert_eq!(eq_write(&s, 0, 10), None, "範囲を読む前は送らない");
        s.eq_range = Some((-60, 60));
        s.eq_gains = vec![0; 8];
        assert_eq!(eq_write(&s, 2, 35), Some([2, 35]));
        assert_eq!(eq_write(&s, 0, 127), Some([0, 60]));
        assert_eq!(eq_write(&s, 7, -128), Some([7, (-60i8) as u8]));
        assert_eq!(eq_write(&s, 8, 0), None, "バンドは 0〜7");
    }

    #[test]
    fn only_a_sennheiser_model_response_verifies_the_device() {
        assert!(is_model_response(&frame(0x1306, b"M5AEBT White\0")));
        assert!(!is_model_response(&frame(0x1386, &[1])), "エラー応答");
        assert!(!is_model_response(&frame(0x0703, &[100])), "別のコマンドの応答");
        assert!(!is_model_response(&Frame { vendor: 0x001D, command: 0x1306, payload: vec![] }), "別メーカー");
    }

    #[test]
    fn spatial_audio_follows_the_observed_notification() {
        let mut s = State::default();
        // 2026-12-04、スマホの公式アプリで空間オーディオをオンにした瞬間に届いた通知
        handle_frame(&frame(0x3685, &[1]), &mut s);
        assert_eq!(s.toggle(Toggle::SpatialAudio), Some(true));
        handle_frame(&frame(0x3685, &[0]), &mut s);
        assert_eq!(s.toggle(Toggle::SpatialAudio), Some(false));
    }

    #[test]
    fn applies_device_settings_observed_on_2026_12_04() {
        let mut s = State::default();
        // 実機から届いた通知: 充電中、操作音のみ、サイドトーン 0、タッチロックなし、ヘッドトラッキングなし
        handle_frame(&frame(0x0682, &[1]), &mut s);
        handle_frame(&frame(0x0882, &[1]), &mut s);
        handle_frame(&frame(0x0886, &[0]), &mut s);
        handle_frame(&frame(0x1687, &[0]), &mut s);
        handle_frame(&frame(0x3683, &[0]), &mut s);
        assert_eq!(s.charging, Some(true));
        assert_eq!(s.prompt_mode, Some(1));
        assert_eq!(s.sidetone, Some(0));
        assert_eq!(s.toggle(Toggle::TouchLock), Some(false));
        assert_eq!(s.toggle(Toggle::HeadTracking), Some(false));
        // 範囲外の値は「読めていない」扱い
        handle_frame(&frame(0x0906, &[9]), &mut s);
        assert_eq!(s.sidetone, None);
        // 書き込みが受理されたら、それぞれの読み取りを送り直す
        assert_eq!(handle_frame(&frame(0x0700, &[]), &mut s), Some(GET_AUTO_OFF));
        assert_eq!(handle_frame(&frame(0x0901, &[]), &mut s), Some(GET_PROMPT_MODE));
        assert_eq!(handle_frame(&frame(0x0905, &[]), &mut s), Some(GET_SIDETONE));
        assert_eq!(get_payload(GET_AUTO_OFF), &[0]);
        assert!(get_payload(GET_SIDETONE).is_empty());
    }

    #[test]
    fn error_marks_feature_unavailable() {
        let mut s = State::default();
        handle_frame(&frame(0x0501, &[1]), &mut s);
        assert_eq!(s.toggle(Toggle::OnHead), Some(true));
        handle_frame(&frame(0x0581, &[0x01]), &mut s);
        assert_eq!(s.toggle(Toggle::OnHead), None);
    }
}

/// 自己診断（`--selftest=<出力ファイル>`）。実機につないで、対応している設定を 1 つずつ
/// 「読む → 変える → 読み直して確かめる → 元に戻す」の順で調べ、結果を文字列で返す。
/// 途中で設定が一時的に切り替わる。通常の常駐とは別に、単独で動かす。
pub fn selftest() -> String {
    use std::fmt::Write as _;
    unsafe {
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
    }
    let mut out = String::new();
    let (tx, rx) = mpsc::channel();
    let (name, session) = match Session::open(&tx, 1) {
        Ok(Some(found)) => found,
        Ok(None) => return "FAIL  no paired device with the GAIA service\n".into(),
        Err(e) => return format!("FAIL  connect: {e}\n"),
    };
    let _ = writeln!(out, "device: {name}");
    let mut link = Link { session: &session, rx: &rx, parser: Parser::default() };
    let mut failures = 0;

    // 読み取りだけの項目
    for (label, get, arg) in [
        ("model", GET_MODEL, &[][..]),
        ("firmware", GET_FIRMWARE, &[]),
        ("battery", GET_BATTERY, &[]),
        ("charging", GET_CHARGING, &[]),
        ("codec", GET_CODEC, &[]),
        ("sample rate", GET_SAMPLE_RATE, &[]),
        ("eq config", GET_EQ_CONFIG, &[]),
    ] {
        match link.request(get, arg) {
            Some(f) if f.kind() == Kind::Response => {
                let _ = writeln!(out, "ok    read  {label:<22} {:02X?}", f.payload);
            }
            other => {
                failures += 1;
                let _ = writeln!(out, "FAIL  read  {label:<22} {}", describe(other.as_ref()));
            }
        }
    }
    if !matches!(link.request(GET_MODEL, &[]), Some(f) if is_model_response(&f)) {
        let _ = writeln!(out, "FAIL  not a Sennheiser device; no settings were written");
        session.close();
        return out;
    }

    // 1 バイトの値を持つ設定: (名前, 読み取り, 読み取りの引数, 書き込み, 試す値の候補, 先にオンにしておく設定)
    let single = |get: u16, set: u16| (get, set);
    let checks: Vec<(&str, (u16, u16), Vec<u8>, Option<Toggle>)> = vec![
        ("noise cancellation", single(0x1A05, 0x1A04), vec![0, 1], None),
        ("transparency", single(0x1805, 0x1804), vec![0, 1], None),
        ("bass boost", single(0x1009, 0x1008), vec![0, 1], None),
        ("on-head detection", single(0x0401, 0x0400), vec![0, 1], None),
        ("smart pause", single(0x080D, 0x080C), vec![0, 1], Some(Toggle::OnHead)),
        ("auto answer", single(0x080B, 0x080A), vec![0, 1], Some(Toggle::OnHead)),
        ("comfort call", single(0x0815, 0x0814), vec![0, 1], None),
        ("spatial audio", single(0x3605, 0x3604), vec![0, 1], None),
        ("head tracking", single(0x3603, 0x3602), vec![0, 1], Some(Toggle::SpatialAudio)),
        ("touch lock", single(0x1607, 0x1606), vec![0, 1], None),
        ("battery protection", single(0x060B, 0x060A), vec![0, 1], None),
        ("tones and voice", single(GET_PROMPT_MODE, SET_PROMPT_MODE), vec![0, 1, 2], None),
        ("call transparency", single(GET_SIDETONE, SET_SIDETONE), vec![0, 3, 5], None),
    ];
    for (label, (get, set), candidates, needs) in checks {
        // 前提になる設定がオフなら、いったんオンにして、終わったら戻す
        let mut restore_prerequisite = None;
        if let Some(pre) = needs {
            let (pre_get, pre_set) = pre.ids();
            if link.read_byte(pre_get, &[]) == Some(0) {
                link.request(pre_set, &[1]);
                restore_prerequisite = Some(pre_set);
            }
        }
        let line = match link.read_byte(get, &[]) {
            None => {
                failures += 1;
                format!("FAIL  read  {label:<22} no valid response")
            }
            Some(original) => {
                let target = candidates.iter().copied().find(|&v| v != original).unwrap_or(original);
                let ack = link.request(set, &[target]);
                let changed = link.read_byte(get, &[]);
                link.request(set, &[original]);
                let restored = link.read_byte(get, &[]);
                let accepted = matches!(&ack, Some(f) if f.kind() == Kind::Response);
                if accepted && changed == Some(target) && restored == Some(original) {
                    format!("ok    write {label:<22} {original} -> {target} -> {original}")
                } else {
                    failures += 1;
                    format!("FAIL  write {label:<22} was {original}, sent {target}: ack {}, read back {changed:?}, after restore {restored:?}", describe(ack.as_ref()))
                }
            }
        };
        let _ = writeln!(out, "{line}");
        if let Some(pre_set) = restore_prerequisite {
            link.request(pre_set, &[0]);
        }
    }

    // 自動電源オフ: [タイマー 0, 秒:u16]
    let read_timer = |link: &mut Link| link.request(GET_AUTO_OFF, &[0]).filter(|f| f.kind() == Kind::Response && f.payload.len() >= 3).map(|f| u16::from_be_bytes([f.payload[1], f.payload[2]]));
    match read_timer(&mut link) {
        None => {
            failures += 1;
            let _ = writeln!(out, "FAIL  read  {:<22} no valid response", "auto power off");
        }
        Some(original) => {
            let target = if original == 1800 { 3600 } else { 1800 };
            let write = |link: &mut Link, seconds: u16| {
                let [hi, lo] = seconds.to_be_bytes();
                link.request(SET_AUTO_OFF, &[0, hi, lo])
            };
            let ack = write(&mut link, target);
            let changed = read_timer(&mut link);
            write(&mut link, original);
            let restored = read_timer(&mut link);
            if changed == Some(target) && restored == Some(original) {
                let _ = writeln!(out, "ok    write {:<22} {original}s -> {target}s -> {original}s", "auto power off");
            } else {
                failures += 1;
                let _ = writeln!(out, "FAIL  write {:<22} was {original}s, sent {target}s: ack {}, read back {changed:?}, after restore {restored:?}", "auto power off", describe(ack.as_ref()));
            }
        }
    }

    // ノイズコントロールのモード: 応答は [モード, 状態] の並び。書き込みは [モード, 状態]
    let read_modes = |link: &mut Link| link.request(GET_MODES, &[]).filter(|f| f.kind() == Kind::Response).map(|f| f.payload);
    for (label, mode) in [("wind noise reduction", 1u8), ("adaptive", 3u8)] {
        let state_of = |table: &Option<Vec<u8>>| table.as_ref()?.chunks_exact(2).find(|pair| pair[0] == mode).map(|pair| pair[1]);
        let original = state_of(&read_modes(&mut link));
        let Some(original) = original else {
            failures += 1;
            let _ = writeln!(out, "FAIL  read  {label:<22} mode {mode} not reported");
            continue;
        };
        let target = u8::from(original == 0);
        let ack = link.request(SET_MODE, &[mode, target]);
        let changed = state_of(&read_modes(&mut link));
        link.request(SET_MODE, &[mode, original]);
        let restored = state_of(&read_modes(&mut link));
        if changed == Some(target) && restored == Some(original) {
            let _ = writeln!(out, "ok    write {label:<22} {original} -> {target} -> {original}");
        } else {
            failures += 1;
            let _ = writeln!(out, "FAIL  write {label:<22} was {original}, sent {target}: ack {}, read back {changed:?}, after restore {restored:?}", describe(ack.as_ref()));
        }
    }

    // 外音取り込みの強さ（0〜100）
    match link.read_byte(GET_TRANSPARENCY, &[]) {
        None => {
            failures += 1;
            let _ = writeln!(out, "FAIL  read  {:<22} no valid response", "transparency level");
        }
        Some(original) => {
            let target = if original == 60 { 40 } else { 60 };
            let ack = link.request(SET_TRANSPARENCY, &[target]);
            let changed = link.read_byte(GET_TRANSPARENCY, &[]);
            link.request(SET_TRANSPARENCY, &[original]);
            let restored = link.read_byte(GET_TRANSPARENCY, &[]);
            if changed == Some(target) && restored == Some(original) {
                let _ = writeln!(out, "ok    write {:<22} {original} -> {target} -> {original}", "transparency level");
            } else {
                failures += 1;
                let _ = writeln!(out, "FAIL  write {:<22} was {original}, sent {target}: ack {}, read back {changed:?}, after restore {restored:?}", "transparency level", describe(ack.as_ref()));
            }
        }
    }

    // イコライザー: バンドごとに読み書きする。応答の最後のバイトがゲイン（0.1 dB 単位）
    let read_gain = |link: &mut Link, band: u8| link.request(GET_EQ_BAND, &[band]).filter(|f| f.kind() == Kind::Response).and_then(|f| f.payload.last().copied());
    for band in 0..8u8 {
        let label = format!("equalizer band {band}");
        let Some(original) = read_gain(&mut link, band) else {
            failures += 1;
            let _ = writeln!(out, "FAIL  read  {label:<22} no valid response");
            continue;
        };
        let target = if original as i8 >= 20 { (original as i8 - 10) as u8 } else { (original as i8 + 10) as u8 };
        let ack = link.request(SET_EQ_BAND, &[band, target]);
        let changed = read_gain(&mut link, band);
        link.request(SET_EQ_BAND, &[band, original]);
        let restored = read_gain(&mut link, band);
        if changed == Some(target) && restored == Some(original) {
            let _ = writeln!(out, "ok    write {label:<22} {} -> {} -> {}", original as i8, target as i8, original as i8);
        } else {
            failures += 1;
            let _ = writeln!(out, "FAIL  write {label:<22} was {}, sent {}: ack {}, read back {changed:?}, after restore {restored:?}", original as i8, target as i8, describe(ack.as_ref()));
        }
    }

    let _ = writeln!(out, "{}", if failures == 0 { "RESULT: all checks passed".to_string() } else { format!("RESULT: {failures} check(s) failed") });
    session.close();
    out
}

/// 自己診断用の、要求と応答を 1 対 1 でやり取りする経路。
struct Link<'a> {
    session: &'a Session,
    rx: &'a Receiver<Msg>,
    parser: Parser,
}

impl Link<'_> {
    /// 送って、その応答（正常またはエラー）を待つ。通知や他の応答は読み捨てる。
    fn request(&mut self, command: u16, payload: &[u8]) -> Option<Frame> {
        self.session.send(command, payload).ok()?;
        let deadline = Instant::now() + Duration::from_secs(3);
        loop {
            match self.rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                Ok(Msg::Data(_, bytes)) => {
                    for frame in self.parser.push(&bytes) {
                        log(&format!("<< {:04X} {:02X?}", frame.command, frame.payload));
                        if frame.base() == command && matches!(frame.kind(), Kind::Response | Kind::Error) {
                            return Some(frame);
                        }
                    }
                }
                Ok(Msg::Cmd(_)) => {}
                Ok(Msg::Closed(_)) | Err(_) => return None,
            }
        }
    }

    /// 1 バイトの値を読む。エラー応答や空の応答は `None`。
    fn read_byte(&mut self, get: u16, payload: &[u8]) -> Option<u8> {
        self.request(get, payload).filter(|f| f.kind() == Kind::Response)?.payload.first().copied()
    }
}

fn describe(frame: Option<&Frame>) -> String {
    match frame {
        None => "no response".into(),
        Some(f) if f.kind() == Kind::Error => format!("error {:02X?}", f.payload),
        Some(f) => format!("ok {:02X?}", f.payload),
    }
}
