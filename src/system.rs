//! このアプリ自身の設定のうち、Windows 側に書き込むもの。
//!
//! - サインイン時の自動起動（`HKCU\...\Run`）
//! - ヘッドホンの Bluetooth 音声（音楽用・通話用のサービス）を Windows に使わせるかどうか

use std::sync::atomic::{AtomicU64, Ordering};

use windows::core::{w, GUID, PCWSTR};
use windows::Win32::Devices::Bluetooth::{
    BluetoothEnumerateInstalledServices, BluetoothFindDeviceClose, BluetoothFindFirstDevice, BluetoothFindNextDevice,
    BluetoothSetServiceState, BLUETOOTH_DEVICE_INFO, BLUETOOTH_DEVICE_SEARCH_PARAMS,
};
use windows::Win32::Foundation::HANDLE;
use windows::Win32::System::Registry::{RegDeleteKeyValueW, RegGetValueW, RegSetKeyValueW, HKEY_CURRENT_USER, REG_SZ, RRF_RT_REG_SZ};

const RUN_KEY: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const RUN_VALUE: PCWSTR = w!("Momentism");

/// サインイン時に起動するよう登録されているか。
pub fn autostart_enabled() -> bool {
    unsafe { RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, RRF_RT_REG_SZ, None, None, None) }.is_ok()
}

/// 自動起動を登録する / 外す。登録するのは、いま動いている実行ファイルの場所。
pub fn set_autostart(on: bool) -> bool {
    if !on {
        let _ = unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE) };
        return !autostart_enabled();
    }
    let Ok(exe) = std::env::current_exe() else { return false };
    let command: Vec<u16> = format!("\"{}\" --hidden", exe.display()).encode_utf16().chain(Some(0)).collect();
    let bytes = (command.len() * 2) as u32;
    unsafe { RegSetKeyValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, REG_SZ.0, Some(command.as_ptr().cast()), bytes) }.is_ok()
}

const GAIA_SERVICE: GUID = GUID::from_u128(0xa2129ff3_081b_4c45_8afe_469d9c4842ec);

const fn bluetooth_service(short: u16) -> GUID {
    GUID::from_u128(((short as u128) << 96) | 0x0000_1000_8000_00805f9b34fb)
}

/// Windows が音を流すのに使うサービス。先頭の 2 つ（音楽用、通話用）が本体で、残りは再生操作用。
const AUDIO_SERVICES: [GUID; 4] =
    [bluetooth_service(0x110B), bluetooth_service(0x111E), bluetooth_service(0x110C), bluetooth_service(0x110E)];

/// このアプリが最後に接続した機器の Bluetooth アドレス（0 はまだ無い）。
static HEADPHONES: AtomicU64 = AtomicU64::new(0);

/// 接続できた機器を覚えておく。音声の設定は、この機器に対して行う。
pub fn remember_headphones(address: u64) {
    HEADPHONES.store(address, Ordering::Relaxed);
}

/// 音声の設定を変える相手。接続したことのある機器があればそれ。まだ無ければ、ペアリング済みの機器のうち
/// 設定用（GAIA）のサービスを持つものを探す。候補が 2 台以上あるときは、取り違えないよう `None` にする。
fn find_headphones() -> Option<BLUETOOTH_DEVICE_INFO> {
    let known = HEADPHONES.load(Ordering::Relaxed);
    let params = BLUETOOTH_DEVICE_SEARCH_PARAMS {
        dwSize: std::mem::size_of::<BLUETOOTH_DEVICE_SEARCH_PARAMS>() as u32,
        fReturnAuthenticated: true.into(),
        fReturnRemembered: true.into(),
        fReturnConnected: true.into(),
        ..Default::default()
    };
    let mut info = BLUETOOTH_DEVICE_INFO { dwSize: std::mem::size_of::<BLUETOOTH_DEVICE_INFO>() as u32, ..Default::default() };
    unsafe {
        let find = BluetoothFindFirstDevice(&params, &mut info).ok()?;
        let mut found = Vec::new();
        loop {
            if known != 0 {
                if info.Address.Anonymous.ullLong == known {
                    found.push(info);
                    break;
                }
            } else if installed_services(&info).contains(&GAIA_SERVICE) {
                found.push(info);
            }
            if BluetoothFindNextDevice(find, &mut info).is_err() {
                break;
            }
        }
        let _ = BluetoothFindDeviceClose(find);
        if found.len() == 1 { found.pop() } else { None }
    }
}

fn installed_services(info: &BLUETOOTH_DEVICE_INFO) -> Vec<GUID> {
    let mut guids = [GUID::zeroed(); 32];
    let mut count = guids.len() as u32;
    let rc = unsafe { BluetoothEnumerateInstalledServices(HANDLE::default(), info, &mut count, Some(guids.as_mut_ptr())) };
    if rc != 0 {
        return Vec::new();
    }
    guids[..(count as usize).min(guids.len())].to_vec()
}

/// Windows が Bluetooth の音声を使わない設定になっているか。ヘッドホンが見つからなければ `None`。
pub fn bluetooth_audio_off() -> Option<bool> {
    let info = find_headphones()?;
    let installed = installed_services(&info);
    Some(!AUDIO_SERVICES[..2].iter().any(|s| installed.contains(s)))
}

/// Bluetooth の音声を使わない / 使う、に切り替える。終わったあとの実際の状態を返す。
/// ドライバーの出し入れを伴うので数秒かかる。画面のスレッドからは呼ばないこと。
pub fn set_bluetooth_audio_off(off: bool) -> Option<bool> {
    let info = find_headphones()?;
    for service in &AUDIO_SERVICES {
        // すでにその状態のサービスや、機器が持たないサービスはエラーになる。結果は読み直して確かめる
        let _ = unsafe { BluetoothSetServiceState(HANDLE::default(), &info, service, u32::from(!off)) };
    }
    // 反映まで少し間がある
    let mut state = bluetooth_audio_off();
    for _ in 0..10 {
        if state == Some(off) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(500));
        state = bluetooth_audio_off();
    }
    state
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_bluetooth_base_uuids() {
        assert_eq!(format!("{:?}", bluetooth_service(0x110B)).to_lowercase(), "0000110b-0000-1000-8000-00805f9b34fb");
    }
    /// 実機が要る: `cargo test -- --ignored bluetooth_audio` 。いまの設定を反転させてから元に戻す。
    #[test]
    #[ignore]
    fn bluetooth_audio_round_trip() {
        let before = bluetooth_audio_off().expect("ペアリング済みのヘッドホンが見つからない");
        assert_eq!(set_bluetooth_audio_off(!before), Some(!before));
        assert_eq!(set_bluetooth_audio_off(before), Some(before));
    }
}
