#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod device;
mod gaia;
mod icon;
mod presets;
mod system;

use std::cell::RefCell;
use std::sync::mpsc::Sender;

use device::{Command, Msg, State, Status, Toggle};
use slint::{ComponentHandle, SharedString};
use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};

slint::include_modules!();

thread_local! {
    /// トレイアイコンはメインスレッド専用なので、ここに置いてツールチップの更新に使う。
    static TRAY: RefCell<Option<TrayIcon>> = const { RefCell::new(None) };
    /// 自分で保存したイコライザー設定。画面の更新もボタンの処理もメインスレッドで行うので、ここに置く。
    static USER_PRESETS: RefCell<Vec<presets::Preset>> = const { RefCell::new(Vec::new()) };
    /// トレイのメニューの「接続 / 切断」。状態に合わせて文言を変えるので持っておく。
    static TRAY_CONNECTION: RefCell<Option<(MenuItem, bool)>> = const { RefCell::new(None) };
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // `--selftest=<ファイル>`: 画面を出さずに実機の全項目を調べ、結果をファイルに書いて終わる。
    // 常駐しているアプリとは同時につなげないので、先にそちらを終了しておくこと。
    if let Some(path) = std::env::args().find_map(|a| a.strip_prefix("--selftest=").map(str::to_owned)) {
        std::fs::write(path, device::selftest())?;
        return Ok(());
    }
    let Some(_instance) = single_instance() else {
        // すでに動いているほうに、ウィンドウを出すよう頼んで終わる
        signal_running_instance();
        return Ok(());
    };
    let start_hidden = std::env::args().any(|a| a == "--hidden");

    let ui = AppWindow::new()?;
    ui.set_app_icon(window_icon_image());
    // 言語は最初の部品を作ったあと、文言を読む前に決める
    let _ = slint::select_bundled_translation(pick_language());
    ui.set_status(status_text(&ui, Status::Connecting));
    // `--page=1` のように、最初に開くページを指定できる（0: ノイズコントロール、1: サウンド、2: 装着と通話、3: 本体、4: アプリ）
    if let Some(page) = std::env::args().find_map(|a| a.strip_prefix("--page=")?.parse::<i32>().ok()) {
        ui.set_page(page.clamp(0, 4));
    }

    let tx = device::spawn(stay_disconnected(), {
        let weak = ui.as_weak();
        move |state: State| {
            let weak = weak.clone();
            let _ = slint::invoke_from_event_loop(move || {
                if let Some(ui) = weak.upgrade() {
                    set_tooltip(&ui, &state);
                    apply(&ui, &state);
                }
            });
        }
    });

    let send = {
        let tx = tx.clone();
        move |cmd: Command| {
            let _ = tx.send(Msg::Cmd(cmd));
        }
    };
    ui.on_toggle({
        let send = send.clone();
        move |key, on| {
            let toggle = match key.as_str() {
                "anc" => Toggle::Anc,
                "transparency" => Toggle::Transparency,
                "bass" => Toggle::BassBoost,
                "onhead" => Toggle::OnHead,
                "smartpause" => Toggle::SmartPause,
                "autoanswer" => Toggle::AutoAnswer,
                "comfortcall" => Toggle::ComfortCall,
                "spatial" => Toggle::SpatialAudio,
                "headtracking" => Toggle::HeadTracking,
                "touchlock" => Toggle::TouchLock,
                "batteryprotection" => Toggle::BatteryProtection,
                _ => return,
            };
            send(Command::SetToggle(toggle, on));
        }
    });
    ui.on_set_mode({
        let send = send.clone();
        move |mode, on| send(Command::SetMode(mode as u8, on))
    });
    ui.on_set_transparency({
        let send = send.clone();
        move |level| send(Command::SetTransparency(level.clamp(0, 100) as u8))
    });
    ui.on_set_auto_off({
        let send = send.clone();
        move |index| {
            if let Some(&seconds) = usize::try_from(index).ok().and_then(|i| device::AUTO_OFF_CHOICES.get(i)) {
                send(Command::SetAutoOff(seconds));
            }
        }
    });
    ui.on_set_prompt_mode({
        let send = send.clone();
        move |mode| send(Command::SetPromptMode(mode.clamp(0, i32::from(device::PROMPT_MODE_MAX)) as u8))
    });
    ui.on_set_sidetone({
        let send = send.clone();
        move |level| send(Command::SetSidetone(level.clamp(0, i32::from(device::SIDETONE_MAX)) as u8))
    });
    ui.on_set_eq_band({
        let send = send.clone();
        move |band, db| send(Command::SetEqBand(band as u8, to_tenths(db)))
    });
    ui.on_apply_eq_preset({
        let send = send.clone();
        let weak = ui.as_weak();
        move |index| {
            match preset_gains(index) {
                Some(gains) => send(Command::SetEq(gains.to_vec())),
                // 「カスタム」を選んでも変えるものが無いので、表示を今の状態に戻す
                None => {
                    if let Some(ui) = weak.upgrade() {
                        sync_preset_index(&ui, &slider_gains(&ui));
                    }
                }
            }
        }
    });
    ui.on_save_eq_preset({
        let weak = ui.as_weak();
        move |name| {
            let Some(ui) = weak.upgrade() else { return };
            let name = presets::clean_name(&name);
            if name.is_empty() {
                ui.set_eq_preset_message(strings(&ui).get_preset_name_empty());
                return;
            }
            if is_reserved_name(&name) {
                ui.set_eq_preset_message(strings(&ui).get_preset_name_reserved());
                return;
            }
            let gains = slider_gains(&ui);
            let result = USER_PRESETS.with(|p| {
                let mut list = p.borrow_mut();
                let before = list.clone();
                match list.iter_mut().find(|p| p.name == name) {
                    Some(existing) => existing.gains = gains,
                    None => list.push(presets::Preset { name: name.clone(), gains }),
                }
                // 書けなかったら一覧も元に戻す（画面とファイルを食い違わせない）
                presets::save(&list).inspect_err(|_| *list = before)
            });
            if let Err(e) = result {
                ui.set_eq_preset_message(fill(strings(&ui).get_preset_save_failed(), e).into());
                return;
            }
            show_preset_list(&ui);
            let saved = USER_PRESETS.with(|p| p.borrow().iter().position(|p| p.name == name));
            if let Some(i) = saved {
                ui.set_eq_preset_index((FIXED_ENTRIES + i) as i32);
            }
            ui.set_eq_preset_message("".into());
            ui.set_eq_naming(false);
        }
    });
    ui.on_delete_eq_preset({
        let weak = ui.as_weak();
        move |index| {
            let Some(ui) = weak.upgrade() else { return };
            let Some(i) = (index as usize).checked_sub(FIXED_ENTRIES) else { return };
            USER_PRESETS.with(|p| {
                let mut list = p.borrow_mut();
                if i < list.len() {
                    let removed = list.remove(i);
                    if presets::save(&list).is_err() {
                        list.insert(i, removed);
                    }
                }
            });
            show_preset_list(&ui);
            // 音は変えていないので、残った中に同じ設定が無ければ「カスタム」になる
            ui.set_eq_preset_index(0);
            sync_preset_index(&ui, &slider_gains(&ui));
        }
    });
    USER_PRESETS.with(|p| *p.borrow_mut() = presets::load());
    ui.set_eq_fixed_count(FIXED_ENTRIES as i32);
    show_preset_list(&ui);
    ui.on_set_connection({
        let tx = tx.clone();
        move |connect| set_connection(&tx, connect)
    });
    ui.on_refresh({
        let send = send.clone();
        move || send(Command::Refresh)
    });

    ui.set_app_version(env!("CARGO_PKG_VERSION").into());
    ui.set_autostart(system::autostart_enabled());
    ui.on_set_autostart({
        let weak = ui.as_weak();
        move |on| {
            system::set_autostart(on);
            if let Some(ui) = weak.upgrade() {
                ui.set_autostart(system::autostart_enabled());
            }
        }
    });
    read_bluetooth_audio(&ui);
    ui.on_set_btaudio_off({
        let weak = ui.as_weak();
        move |off| {
            if let Some(ui) = weak.upgrade() {
                ui.set_btaudio_busy(true);
            }
            show_bluetooth_audio(weak.clone(), move || system::set_bluetooth_audio_off(off));
        }
    });

    // 閉じるボタンでは終了せず、トレイに残す
    ui.window().on_close_requested(|| slint::CloseRequestResponse::HideWindow);

    setup_tray(&ui, tx.clone())?;
    listen_for_second_launch(show_window_fn(&ui, tx.clone()));

    if !start_hidden {
        ui.show()?;
    }
    slint::run_event_loop_until_quit()?;

    let _ = tx.send(Msg::Cmd(Command::Quit));
    TRAY.with(|t| t.borrow_mut().take());
    Ok(())
}

/// Windows の Bluetooth 音声の設定を別スレッドで読み（または変え）、結果をスイッチに映す。
fn show_bluetooth_audio(weak: slint::Weak<AppWindow>, work: impl FnOnce() -> Option<bool> + Send + 'static) {
    let _ = std::thread::Builder::new().name("bluetooth-audio".into()).spawn(move || {
        let state = work();
        let _ = slint::invoke_from_event_loop(move || {
            if let Some(ui) = weak.upgrade() {
                ui.set_btaudio_available(state.is_some());
                ui.set_btaudio_off(state == Some(true));
                ui.set_btaudio_busy(false);
            }
        });
    });
}

fn read_bluetooth_audio(ui: &AppWindow) {
    show_bluetooth_audio(ui.as_weak(), system::bluetooth_audio_off);
}

fn apply(ui: &AppWindow, s: &State) {
    if let Some(address) = s.address {
        system::remember_headphones(address);
    }
    // つながった直後に読み直す（起動後にペアリングした場合のため）
    if s.connected && !ui.get_connected() && !ui.get_btaudio_busy() {
        read_bluetooth_audio(ui);
    }
    ui.set_paused(s.status == Status::Paused);
    ui.set_connected(s.connected);
    ui.set_status(status_text(ui, s.status));
    ui.set_device_name(s.name.as_str().into());
    ui.set_model(s.model.as_str().into());
    ui.set_firmware(s.firmware.as_str().into());
    ui.set_battery(s.battery.map_or(-1, i32::from));
    ui.set_codec(codec_text(ui, s).into());
    ui.set_auto_off(s.auto_off_seconds.map(|sec| auto_off_text(ui, sec)).unwrap_or_default().into());

    macro_rules! toggle {
        ($t:expr, $available:ident, $value:ident) => {
            ui.$available(s.toggle($t).is_some());
            ui.$value(s.toggle($t).unwrap_or(false));
        };
    }
    toggle!(Toggle::Anc, set_anc_available, set_anc);
    toggle!(Toggle::Transparency, set_transparency_toggle_available, set_transparency_on);
    toggle!(Toggle::BassBoost, set_bass_available, set_bass);
    toggle!(Toggle::OnHead, set_onhead_available, set_onhead);
    toggle!(Toggle::SmartPause, set_smartpause_available, set_smartpause);
    toggle!(Toggle::AutoAnswer, set_autoanswer_available, set_autoanswer);
    toggle!(Toggle::ComfortCall, set_comfortcall_available, set_comfortcall);
    toggle!(Toggle::SpatialAudio, set_spatial_available, set_spatial);
    toggle!(Toggle::HeadTracking, set_headtracking_available, set_headtracking);
    toggle!(Toggle::TouchLock, set_touchlock_available, set_touchlock);
    toggle!(Toggle::BatteryProtection, set_batteryprotection_available, set_batteryprotection);

    ui.set_charging(s.charging == Some(true));
    ui.set_auto_off_available(s.auto_off_seconds.is_some());
    // 一覧に無い秒数（他のアプリで設定された値）は、どれも選んでいない状態にする
    let auto_off_index = s.auto_off_seconds.and_then(|sec| device::AUTO_OFF_CHOICES.iter().position(|&c| c == sec));
    ui.set_auto_off_index(auto_off_index.map_or(-1, |i| i as i32));
    ui.set_prompt_available(s.prompt_mode.is_some());
    ui.set_prompt_index(s.prompt_mode.map_or(-1, i32::from));
    ui.set_sidetone_available(s.sidetone.is_some());
    ui.set_sidetone_level(f32::from(s.sidetone.unwrap_or(0)));

    ui.set_modes_available(s.modes[1..].iter().any(Option::is_some));
    ui.set_mode_wind(s.modes[1].unwrap_or(0) != 0);
    ui.set_mode_adaptive(s.modes[3].unwrap_or(0) != 0);
    ui.set_transparency_available(s.transparency.is_some());
    ui.set_transparency_level(f32::from(s.transparency.unwrap_or(0)));

    // イコライザー（この画面は 8 バンド前提。機種が違えば出さない）
    let eq_ready = s.eq_gains.len() == EQ_BANDS && s.eq_range.is_some();
    ui.set_eq_available(eq_ready);
    if eq_ready {
        let (min, max) = s.eq_range.unwrap_or((-60, 60));
        ui.set_eq_min(f32::from(min) / 10.0);
        ui.set_eq_max(f32::from(max) / 10.0);
        let db = |i: usize| f32::from(s.eq_gains[i]) / 10.0;
        ui.set_eq0(db(0));
        ui.set_eq1(db(1));
        ui.set_eq2(db(2));
        ui.set_eq3(db(3));
        ui.set_eq4(db(4));
        ui.set_eq5(db(5));
        ui.set_eq6(db(6));
        ui.set_eq7(db(7));
        let labels: Vec<slint::SharedString> = (0..EQ_BANDS).map(|i| frequency_label(s.eq_frequencies.get(i).copied()).into()).collect();
        ui.set_eq_labels(slint::ModelRc::new(slint::VecModel::from(labels)));
        if let Ok(gains) = <[i8; EQ_BANDS]>::try_from(s.eq_gains.as_slice()) {
            sync_preset_index(ui, &gains);
        }
    }
}

const EQ_BANDS: usize = presets::BANDS;

/// 最初から入っているプリセット（公式アプリの「マイサウンド」の値とは別物）。単位は 0.1 dB。
/// バンドは低い方から 90 Hz, 325 Hz, 1.5 kHz, 2.5 kHz, 4.5 kHz, 8 kHz, 13 kHz, 16 kHz。
const BUILTIN_PRESETS: [[i8; EQ_BANDS]; 5] = [
    [0, 0, 0, 0, 0, 0, 0, 0], // フラット
    [50, 30, 0, 0, 0, 0, 0, 0], // 低音強調
    [0, 0, 0, 10, 20, 40, 50, 50], // 高音強調
    [-20, -10, 20, 30, 30, 10, 0, -10], // ボーカル
    [50, 30, -10, -20, 0, 20, 40, 50], // ドンシャリ
];

/// 組み込みプリセットの名前（`BUILTIN_PRESETS` と同じ順）。
fn builtin_names(ui: &AppWindow) -> [slint::SharedString; 5] {
    let s = strings(ui);
    [s.get_preset_flat(), s.get_preset_bass(), s.get_preset_treble(), s.get_preset_vocal(), s.get_preset_v_shape()]
}

/// 「カスタム」と組み込みプリセットの名前（英語。`ui/app.slint` の `Strings` と同じ文言）。
const RESERVED_NAMES: [&str; 6] = ["Custom", "Flat", "Bass boost", "Treble boost", "Vocal", "V-shape"];
/// 同梱している翻訳。予約名の訳を拾うのに使う。
const TRANSLATIONS: [&str; 1] = [include_str!("../lang/ja/LC_MESSAGES/momentism.po")];

/// 保存する名前として使えないか。表示言語を切り替えても同じ名前が 2 つ並ばないよう、
/// どの言語の「カスタム」・組み込みプリセット名とも重ならないようにする（大文字小文字は区別しない）。
fn is_reserved_name(name: &str) -> bool {
    let name = name.to_lowercase();
    if RESERVED_NAMES.iter().any(|r| r.to_lowercase() == name) {
        return true;
    }
    TRANSLATIONS.iter().any(|po| {
        let mut reserved = false;
        po.lines().any(|line| {
            if let Some(id) = line.strip_prefix("msgid ") {
                reserved = RESERVED_NAMES.contains(&id.trim().trim_matches('"'));
                false
            } else if let Some(text) = line.strip_prefix("msgstr ") {
                std::mem::take(&mut reserved) && text.trim().trim_matches('"').to_lowercase() == name
            } else {
                false
            }
        })
    })
}

/// 一覧の先頭から、削除できない項目の数（カスタム + 組み込み）。その後ろに保存したものが続く。
const FIXED_ENTRIES: usize = 1 + BUILTIN_PRESETS.len();

/// 一覧の `index` 番目のゲイン。「カスタム」や範囲外は `None`。
fn preset_gains(index: i32) -> Option<[i8; EQ_BANDS]> {
    let i = usize::try_from(index).ok()?.checked_sub(1)?;
    match BUILTIN_PRESETS.get(i) {
        Some(gains) => Some(*gains),
        None => USER_PRESETS.with(|p| p.borrow().get(i - BUILTIN_PRESETS.len()).map(|p| p.gains)),
    }
}

/// いまスライダーに出ている値（0.1 dB 単位）。
fn slider_gains(ui: &AppWindow) -> [i8; EQ_BANDS] {
    [ui.get_eq0(), ui.get_eq1(), ui.get_eq2(), ui.get_eq3(), ui.get_eq4(), ui.get_eq5(), ui.get_eq6(), ui.get_eq7()].map(to_tenths)
}

/// プリセットの名前一覧を画面に渡す。
fn show_preset_list(ui: &AppWindow) {
    let mut names: Vec<slint::SharedString> = vec![strings(ui).get_preset_custom()];
    names.extend(builtin_names(ui));
    USER_PRESETS.with(|p| names.extend(p.borrow().iter().map(|p| slint::SharedString::from(p.name.as_str()))));
    ui.set_eq_preset_names(slint::ModelRc::new(slint::VecModel::from(names)));
}

/// 選択表示を今のゲインに合わせる。選択中のものが一致していればそのまま、
/// そうでなければ最初に一致したもの、どれとも違えば「カスタム」。
fn sync_preset_index(ui: &AppWindow, gains: &[i8; EQ_BANDS]) {
    let current = ui.get_eq_preset_index();
    if preset_gains(current).as_ref() == Some(gains) {
        return;
    }
    let total = FIXED_ENTRIES + USER_PRESETS.with(|p| p.borrow().len());
    let found = (1..total as i32).find(|&i| preset_gains(i).as_ref() == Some(gains)).unwrap_or(0);
    if found != current {
        ui.set_eq_preset_index(found);
    }
}

fn frequency_label(hz: Option<u16>) -> String {
    match hz {
        Some(hz) if hz >= 1000 && hz % 1000 == 0 => format!("{}k", hz / 1000),
        Some(hz) if hz >= 1000 => format!("{:.1}k", f32::from(hz) / 1000.0),
        Some(hz) => hz.to_string(),
        None => String::new(),
    }
}

/// 「切断したまま」の目印ファイル。あれば、次に起動したときもつなぎに行かない。
fn stay_disconnected_flag() -> Option<std::path::PathBuf> {
    Some(presets::data_dir()?.join("stay-disconnected"))
}

fn stay_disconnected() -> bool {
    stay_disconnected_flag().is_some_and(|p| p.exists())
}

/// 接続する / 切断したままにする。選んだ状態は次回の起動にも引き継ぐ。
fn set_connection(tx: &Sender<Msg>, connect: bool) {
    if let Some(flag) = stay_disconnected_flag() {
        if connect {
            let _ = std::fs::remove_file(&flag);
        } else if let Some(dir) = flag.parent() {
            let _ = std::fs::create_dir_all(dir);
            let _ = std::fs::write(&flag, "");
        }
    }
    let _ = tx.send(Msg::Cmd(if connect { Command::Connect } else { Command::Disconnect }));
}

/// Rust 側で使う文言（`ui/app.slint` の `Strings`）。
fn strings(ui: &AppWindow) -> Strings<'_> {
    ui.global::<Strings>()
}

/// 文言の中の `%s` を値に置き換える。
fn fill(template: SharedString, value: impl std::fmt::Display) -> String {
    template.replace("%s", &value.to_string())
}

fn status_text(ui: &AppWindow, status: Status) -> SharedString {
    let s = strings(ui);
    match status {
        Status::Connecting => s.get_connecting(),
        Status::Connected => s.get_connected(),
        Status::Disconnected => s.get_disconnected(),
        Status::NotPaired => s.get_not_paired(),
        Status::Unreachable => s.get_unreachable(),
        Status::Paused => s.get_paused(),
    }
}

/// 表示言語（`lang/` の下のフォルダー名）。`--lang=ja` のように指定されていればそれを、
/// 無ければ Windows の表示言語を使う。訳の無い言語は英語にする。
fn pick_language() -> &'static str {
    use windows::Win32::Globalization::GetUserDefaultUILanguage;
    const LANGUAGES: [(&str, u16); 1] = [("ja", 0x11)]; // (フォルダー名, Windows の主言語 ID)
    if let Some(arg) = std::env::args().find_map(|a| a.strip_prefix("--lang=").map(str::to_lowercase)) {
        return LANGUAGES.iter().find(|(code, _)| arg.starts_with(code)).map_or("en", |(code, _)| code);
    }
    let primary = unsafe { GetUserDefaultUILanguage() } & 0x3FF;
    LANGUAGES.iter().find(|(_, id)| *id == primary).map_or("en", |(code, _)| code)
}

/// dB を、ヘッドホンに送る 0.1 dB 単位の値にする。
fn to_tenths(db: f32) -> i8 {
    (db * 10.0).round().clamp(-128.0, 127.0) as i8
}

/// コーデック番号の表示名。実機で確認できたものだけ名前を付け、それ以外は番号のまま出す。
fn codec_name(ui: &AppWindow, id: u8) -> String {
    match id {
        0x05 => "aptX HD".into(),
        0x0B => "USB".into(),
        other => fill(strings(ui).get_codec_unknown(), format!("0x{other:02X}")),
    }
}

/// 「USB · 96 kHz」のように、コーデック名とサンプルレートを並べる。
fn codec_text(ui: &AppWindow, s: &State) -> String {
    let Some(codec) = s.codec else {
        return String::new();
    };
    match s.sample_rate_hz {
        Some(hz) if hz % 1000 == 0 => format!("{} · {} kHz", codec_name(ui, codec), hz / 1000),
        Some(hz) => format!("{} · {:.1} kHz", codec_name(ui, codec), f64::from(hz) / 1000.0),
        None => codec_name(ui, codec),
    }
}

/// ヘッドホンは秒で返す（実機で 900 = 15 分）。
fn auto_off_text(ui: &AppWindow, seconds: u16) -> String {
    match seconds {
        0 => strings(ui).get_off().into(),
        s if s % 60 == 0 => fill(strings(ui).get_minutes(), s / 60),
        s => fill(strings(ui).get_seconds(), s),
    }
}

fn set_tooltip(ui: &AppWindow, s: &State) {
    let text = match (s.connected, s.battery) {
        (true, Some(b)) => format!("{} — {b}%", s.name),
        (true, None) => s.name.clone(),
        (false, _) => format!("Momentism — {}", strings(ui).get_tray_not_connected()),
    };
    TRAY.with(|t| {
        if let Some(tray) = t.borrow().as_ref() {
            let _ = tray.set_tooltip(Some(text));
        }
    });
    // メニューの文言: 切断中なら「接続」、それ以外は「切断」
    let paused = s.status == Status::Paused;
    TRAY_CONNECTION.with(|c| {
        if let Some((item, was_paused)) = c.borrow_mut().as_mut() {
            if *was_paused != paused {
                *was_paused = paused;
                let label = if paused { strings(ui).get_tray_connect() } else { strings(ui).get_tray_disconnect() };
                item.set_text(label.as_str());
            }
        }
    });
}

fn setup_tray(ui: &AppWindow, tx: Sender<Msg>) -> Result<(), Box<dyn std::error::Error>> {
    let open = MenuItem::new(strings(ui).get_tray_open().as_str(), true, None);
    let paused = stay_disconnected();
    let connection_label = if paused { strings(ui).get_tray_connect() } else { strings(ui).get_tray_disconnect() };
    let connection = MenuItem::new(connection_label.as_str(), true, None);
    let quit = MenuItem::new(strings(ui).get_tray_quit().as_str(), true, None);
    let menu = Menu::new();
    menu.append_items(&[&open, &connection, &PredefinedMenuItem::separator(), &quit])?;
    let connection_id = connection.id().clone();
    TRAY_CONNECTION.with(|c| *c.borrow_mut() = Some((connection, paused)));

    let tray = TrayIconBuilder::new()
        .with_icon(tray_icon_image()?)
        .with_tooltip("Momentism")
        .with_menu(Box::new(menu))
        .with_menu_on_left_click(false)
        .build()?;
    TRAY.with(|t| *t.borrow_mut() = Some(tray));

    let show = show_window_fn(ui, tx.clone());

    let (open_id, quit_id) = (open.id().clone(), quit.id().clone());
    MenuEvent::set_event_handler(Some({
        let show = show.clone();
        move |event: MenuEvent| {
            if event.id == open_id {
                show();
            } else if event.id == connection_id {
                let tx = tx.clone();
                let _ = slint::invoke_from_event_loop(move || {
                    // いま切断中なら接続、そうでなければ切断
                    let paused = TRAY_CONNECTION.with(|c| c.borrow().as_ref().is_some_and(|(_, paused)| *paused));
                    set_connection(&tx, paused);
                });
            } else if event.id == quit_id {
                let _ = slint::invoke_from_event_loop(|| {
                    let _ = slint::quit_event_loop();
                });
            }
        }
    }));
    TrayIconEvent::set_event_handler(Some(move |event: TrayIconEvent| {
        if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = event {
            show();
        }
    }));
    Ok(())
}

/// 通知領域用のアイコン。台座のない単色のヘッドホンを、通知領域の実寸で描く。
/// 色はタスクバーの明暗に合わせる（暗いタスクバーには白、明るいタスクバーには濃い灰色）。
fn tray_icon_image() -> Result<Icon, tray_icon::BadIcon> {
    use windows::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXSMICON};
    // 通知領域の小アイコンの実寸（100% で 16px、150% で 24px など）
    let size = unsafe { GetSystemMetrics(SM_CXSMICON) }.clamp(16, 64) as u32;
    let rgb = if taskbar_is_light() { [0x1A, 0x1A, 0x1A] } else { [0xFF, 0xFF, 0xFF] };
    Icon::from_rgba(icon::render(size, icon::Style::Glyph { rgb }), size, size)
}

/// タイトルバーとタスクバー用のアイコン（青い台座つき）。
fn window_icon_image() -> slint::Image {
    const SIZE: u32 = 64;
    let pixels = icon::render(SIZE, icon::Style::App);
    slint::Image::from_rgba8(slint::SharedPixelBuffer::clone_from_slice(&pixels, SIZE, SIZE))
}

/// Windows の「既定の Windows モード」がライトかどうか。読めなければダーク扱い。
fn taskbar_is_light() -> bool {
    use windows::core::w;
    use windows::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
    let mut value = 0u32;
    let mut size = std::mem::size_of::<u32>() as u32;
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("SystemUsesLightTheme"),
            RRF_RT_REG_DWORD,
            None,
            Some(std::ptr::addr_of_mut!(value).cast()),
            Some(&mut size),
        )
    };
    status.is_ok() && value == 1
}

/// ウィンドウを出して最新の状態を読み直す処理。どのスレッドから呼んでもよい。
fn show_window_fn(ui: &AppWindow, tx: Sender<Msg>) -> impl Fn() + Clone + Send + 'static {
    let weak = ui.as_weak();
    move || {
        let weak = weak.clone();
        let tx = tx.clone();
        let _ = slint::invoke_from_event_loop(move || {
            if let Some(ui) = weak.upgrade() {
                let _ = ui.show();
                ui.window().set_minimized(false);
                bring_to_front();
                let _ = tx.send(Msg::Cmd(Command::Refresh));
            }
        });
    }
}

/// 自分のウィンドウを手前に出す。
fn bring_to_front() {
    use windows::core::w;
    use windows::Win32::System::Threading::GetCurrentProcessId;
    use windows::Win32::Foundation::HWND;
    use windows::Win32::UI::WindowsAndMessaging::{FindWindowExW, GetWindowThreadProcessId, IsWindowVisible, SetForegroundWindow};
    unsafe {
        // 同じ題名のウィンドウは複数ありうる（見えない補助ウィンドウや他人のもの）。
        // 自分のプロセスの、見えているものだけを相手にする。
        let mut hwnd = HWND::default();
        while let Ok(next) = FindWindowExW(None, hwnd, None, w!("Momentism")) {
            hwnd = next;
            let mut pid = 0u32;
            GetWindowThreadProcessId(hwnd, Some(&mut pid));
            if pid == GetCurrentProcessId() && IsWindowVisible(hwnd).as_bool() {
                let _ = SetForegroundWindow(hwnd);
                return;
            }
        }
    }
}

const SHOW_EVENT: windows::core::PCWSTR = windows::core::w!("Local\\MomentismShowWindow");

/// 2 つ目の起動から「ウィンドウを出して」の合図が来たら `show` を呼ぶ。
fn listen_for_second_launch(show: impl Fn() + Send + 'static) {
    use windows::Win32::Foundation::WAIT_OBJECT_0;
    use windows::Win32::System::Threading::{CreateEventW, WaitForSingleObject, INFINITE};
    // 自動リセットのイベント。合図 1 回につき 1 回だけ起きる
    let Ok(event) = (unsafe { CreateEventW(None, false, false, SHOW_EVENT) }) else { return };
    let event = event.0 as isize; // ハンドルはスレッドをまたいで使える。アプリが終わるまで閉じない
    let _ = std::thread::Builder::new().name("second-launch".into()).spawn(move || {
        let event = windows::Win32::Foundation::HANDLE(event as _);
        while unsafe { WaitForSingleObject(event, INFINITE) } == WAIT_OBJECT_0 {
            show();
        }
    });
}

/// すでに動いているアプリに、ウィンドウを出すよう合図する。
fn signal_running_instance() {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::Threading::{OpenEventW, SetEvent, EVENT_MODIFY_STATE};
    use windows::Win32::UI::WindowsAndMessaging::{AllowSetForegroundWindow, ASFW_ANY};
    unsafe {
        // 起動した側（いま前面にいる自分）が許可しないと、相手は前面に出られない
        let _ = AllowSetForegroundWindow(ASFW_ANY);
        if let Ok(event) = OpenEventW(EVENT_MODIFY_STATE, false, SHOW_EVENT) {
            let _ = SetEvent(event);
            let _ = CloseHandle(event);
        }
    }
}

/// 二重起動を防ぐ。すでに起動していれば `None`。
fn single_instance() -> Option<windows::Win32::Foundation::HANDLE> {
    use windows::core::w;
    use windows::Win32::Foundation::{GetLastError, ERROR_ALREADY_EXISTS};
    use windows::Win32::System::Threading::CreateMutexW;
    unsafe {
        let handle = CreateMutexW(None, true, w!("Local\\MomentismSingleInstance")).ok()?;
        (GetLastError() != ERROR_ALREADY_EXISTS).then_some(handle)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preset_index_maps_to_builtin_then_saved() {
        USER_PRESETS.with(|p| *p.borrow_mut() = vec![presets::Preset { name: "自作".into(), gains: [1, 2, 3, 4, 5, 6, 7, 8] }]);
        assert_eq!(preset_gains(0), None, "先頭はカスタム");
        assert_eq!(preset_gains(1), Some([0; EQ_BANDS]), "フラット");
        assert_eq!(preset_gains(FIXED_ENTRIES as i32), Some([1, 2, 3, 4, 5, 6, 7, 8]));
        assert_eq!(preset_gains(FIXED_ENTRIES as i32 + 1), None);
        assert_eq!(preset_gains(-1), None);
    }

    #[test]
    fn preset_names_are_reserved_in_every_language() {
        for name in ["Flat", "flat", "フラット", "カスタム", "ドンシャリ", "V-shape"] {
            assert!(is_reserved_name(name), "{name}");
        }
        // 予約名ではない訳語や、ふつうの名前は使える
        for name in ["保存", "夜用", "Rock"] {
            assert!(!is_reserved_name(name), "{name}");
        }
    }

    #[test]
    fn builtin_presets_fit_the_headphone_range() {
        for gains in BUILTIN_PRESETS {
            assert!(gains.iter().all(|g| (-60..=60).contains(g)), "{gains:?}");
        }
    }
}
