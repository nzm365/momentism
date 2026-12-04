//! 自分で保存したイコライザー設定の読み書き。
//!
//! 保存先は `%APPDATA%\momentism\eq-presets.txt`。1 行に 1 件で、
//! `名前<TAB>g0,g1,...,g7`（ゲインは 0.1 dB 単位の整数）。メモ帳で直せる形にしてある。

use std::path::PathBuf;

pub const BANDS: usize = 8;
/// 名前の長さの上限（文字数）。
pub const MAX_NAME_CHARS: usize = 24;

#[derive(Clone, Debug, PartialEq)]
pub struct Preset {
    pub name: String,
    /// 低い帯域から順に、0.1 dB 単位。
    pub gains: [i8; BANDS],
}

/// 入力された名前を保存できる形に整える。タブや改行は空白にし、前後の空白を落として長さを切る。
pub fn clean_name(raw: &str) -> String {
    let flat: String = raw.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    flat.trim().chars().take(MAX_NAME_CHARS).collect::<String>().trim_end().to_string()
}

/// 読めない行は飛ばす。同じ名前が複数あれば後の行を採る。
pub fn parse(text: &str) -> Vec<Preset> {
    let mut out: Vec<Preset> = Vec::new();
    for line in text.lines() {
        let Some((name, values)) = line.split_once('\t') else {
            continue;
        };
        let name = clean_name(name);
        let parsed: Result<Vec<i8>, _> = values.split(',').map(|v| v.trim().parse::<i8>()).collect();
        let Ok(Ok(gains)) = parsed.map(<[i8; BANDS]>::try_from) else {
            continue;
        };
        if name.is_empty() {
            continue;
        }
        match out.iter_mut().find(|p| p.name == name) {
            Some(existing) => existing.gains = gains,
            None => out.push(Preset { name, gains }),
        }
    }
    out
}

pub fn serialize(presets: &[Preset]) -> String {
    let mut out = String::new();
    for p in presets {
        let values: Vec<String> = p.gains.iter().map(i8::to_string).collect();
        out.push_str(&p.name);
        out.push('\t');
        out.push_str(&values.join(","));
        out.push('\n');
    }
    out
}

/// このアプリのデータ置き場（`%APPDATA%\momentism`）。
pub fn data_dir() -> Option<PathBuf> {
    Some(PathBuf::from(std::env::var_os("APPDATA")?).join("momentism"))
}

fn path() -> Option<PathBuf> {
    Some(data_dir()?.join("eq-presets.txt"))
}

/// ファイルが無い、読めないときは空。
pub fn load() -> Vec<Preset> {
    path().and_then(|p| std::fs::read_to_string(p).ok()).map(|text| parse(&text)).unwrap_or_default()
}

/// 書きかけで壊れないよう、別名で書いてから置き換える。
pub fn save(presets: &[Preset]) -> std::io::Result<()> {
    let path = path().ok_or_else(|| std::io::Error::new(std::io::ErrorKind::NotFound, "APPDATA が分からない"))?;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, serialize(presets))?;
    std::fs::rename(&tmp, &path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips() {
        let presets = vec![
            Preset { name: "夜用".into(), gains: [-60, -25, 0, 5, 10, 15, 60, 0] },
            Preset { name: "Rock 2".into(), gains: [40, 20, 0, -10, 0, 10, 30, 40] },
        ];
        assert_eq!(parse(&serialize(&presets)), presets);
    }

    #[test]
    fn skips_broken_lines_and_keeps_the_later_duplicate() {
        let text = "A\t1,2,3,4,5,6,7,8\nタブなし\nB\t1,2,3\nC\t1,2,3,4,5,6,7,999\n\t0,0,0,0,0,0,0,0\nA\t0,0,0,0,0,0,0,9\r\n";
        assert_eq!(parse(text), vec![Preset { name: "A".into(), gains: [0, 0, 0, 0, 0, 0, 0, 9] }]);
    }

    #[test]
    fn cleans_names() {
        assert_eq!(clean_name("  低音\tつよめ\n "), "低音 つよめ");
        assert_eq!(clean_name("   "), "");
        assert_eq!(clean_name(&"あ".repeat(40)).chars().count(), MAX_NAME_CHARS);
    }
}
