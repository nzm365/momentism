//! アイコンを数式から描く。外部の画像ファイルや画像ライブラリは使わない。
//!
//! 同じ絵柄を、置かれる場所ごとに描き分ける:
//! - `Style::App`: 角丸の青い台座に白いヘッドホン。実行ファイル、タイトルバー、タスクバー用。
//! - `Style::Glyph`: 台座なしのヘッドホンだけ。通知領域（トレイ）用。
//!
//! 拡大縮小ではなく、要求された大きさごとに描き直す。16px のような小さいサイズでは
//! 線を太らせて、つぶれたりかすれたりしないようにしている。
//!
//! このファイルは `build.rs` からも `#[path]` で取り込まれる（実行ファイルに埋め込む .ico を作るため）。

#[derive(Clone, Copy)]
pub enum Style {
    App,
    Glyph { rgb: [u8; 3] },
}

/// `size`×`size` の RGBA（アルファは乗算していない）を返す。
pub fn render(size: u32, style: Style) -> Vec<u8> {
    const SUB: u32 = 4; // 1 ピクセルを 4×4 に分けて面積で塗る（アンチエイリアス）
    let n = size as f32;
    let glyph = match style {
        Style::App => Glyph::new(0.5, 0.5, 0.25, 0.062_f32.max(1.15 / n), n),
        Style::Glyph { .. } => Glyph::new(0.5, 0.5, 0.39, 0.105_f32.max(1.45 / n), n),
    };

    let mut out = vec![0u8; (size * size * 4) as usize];
    for y in 0..size {
        for x in 0..size {
            let (mut plate, mut mark) = (0u32, 0u32);
            for sy in 0..SUB {
                for sx in 0..SUB {
                    let u = (x as f32 + (sx as f32 + 0.5) / SUB as f32) / n;
                    let v = (y as f32 + (sy as f32 + 0.5) / SUB as f32) / n;
                    if matches!(style, Style::App) && rounded_rect(u, v, 0.03, 0.03, 0.97, 0.97, 0.22) {
                        plate += 1;
                    }
                    if glyph.contains(u, v) {
                        mark += 1;
                    }
                }
            }
            let total = (SUB * SUB) as f32;
            let (plate, mark) = (plate as f32 / total, mark as f32 / total);
            let px = &mut out[((y * size + x) * 4) as usize..][..4];
            match style {
                Style::App => {
                    // 台座は上が明るく下が濃い青のグラデーション。その上に白でヘッドホン。
                    let t = (y as f32 + 0.5) / n;
                    let base = [lerp(0x4F, 0x0F, t), lerp(0xC3, 0x6C, t), lerp(0xFF, 0xD9, t)];
                    for c in 0..3 {
                        px[c] = (base[c] + (255.0 - base[c]) * mark).round() as u8;
                    }
                    px[3] = (plate.max(mark) * 255.0).round() as u8;
                }
                Style::Glyph { rgb } => {
                    px[..3].copy_from_slice(&rgb);
                    px[3] = (mark * 255.0).round() as u8;
                }
            }
        }
    }
    out
}

fn lerp(a: u8, b: u8, t: f32) -> f32 {
    a as f32 + (b as f32 - a as f32) * t
}

fn rounded_rect(u: f32, v: f32, x0: f32, y0: f32, x1: f32, y1: f32, r: f32) -> bool {
    if u < x0 || u > x1 || v < y0 || v > y1 {
        return false;
    }
    let cx = u.clamp(x0 + r, x1 - r);
    let cy = v.clamp(y0 + r, y1 - r);
    (u - cx).powi(2) + (v - cy).powi(2) <= r * r
}

/// ヘッドホンの形: 上半分の弧（ヘッドバンド）と、左右のイヤーカップ。座標は 0〜1。
struct Glyph {
    cx: f32,
    cy: f32,
    radius: f32,
    stroke: f32,
    cup_width: f32,
    cup_height: f32,
}

impl Glyph {
    /// `middle` は絵柄全体（ヘッドバンドの上端からカップの下端まで）の上下の中心。
    fn new(cx: f32, middle: f32, radius: f32, stroke: f32, pixels: f32) -> Self {
        let cup_height = radius * 1.05;
        // 弧の中心は絵柄の中心より少し下にある。線の太さはサイズで変わるので、そのつど求める
        let cy = middle + (radius + stroke * 0.5 - cup_height) * 0.5;
        // カップの幅は、小さいサイズでも 2px 以上になるようにする
        let cup_width = (radius * 0.50).max(2.2 / pixels);
        Glyph { cx, cy, radius, stroke, cup_width, cup_height }
    }

    fn contains(&self, u: f32, v: f32) -> bool {
        let d = ((u - self.cx).powi(2) + (v - self.cy).powi(2)).sqrt();
        let band = v <= self.cy + self.stroke * 0.5 && (d - self.radius).abs() <= self.stroke * 0.5;
        if band {
            return true;
        }
        let outer = self.radius + self.stroke * 0.5;
        let (top, bottom) = (self.cy - self.stroke * 0.2, self.cy + self.cup_height);
        let corner = self.cup_width * 0.42;
        let left = self.cx - outer;
        let right = self.cx + outer;
        rounded_rect(u, v, left, top, left + self.cup_width, bottom, corner)
            || rounded_rect(u, v, right - self.cup_width, top, right, bottom, corner)
    }
}

/// 複数サイズを 1 つにまとめた .ico を作る。各サイズは 32 ビットの BMP 形式で入れる。
#[allow(dead_code)]
pub fn build_ico(sizes: &[u32], style: Style) -> Vec<u8> {
    let images: Vec<Vec<u8>> = sizes.iter().map(|&s| ico_bitmap(s, &render(s, style))).collect();

    let mut out = Vec::new();
    out.extend_from_slice(&[0, 0, 1, 0]);
    out.extend_from_slice(&(sizes.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * sizes.len();
    for (&size, image) in sizes.iter().zip(&images) {
        let dim = if size >= 256 { 0 } else { size as u8 }; // 256 は 0 と書く決まり
        out.extend_from_slice(&[dim, dim, 0, 0, 1, 0, 32, 0]);
        out.extend_from_slice(&(image.len() as u32).to_le_bytes());
        out.extend_from_slice(&(offset as u32).to_le_bytes());
        offset += image.len();
    }
    for image in &images {
        out.extend_from_slice(image);
    }
    out
}

fn ico_bitmap(size: u32, rgba: &[u8]) -> Vec<u8> {
    let mask_row = ((size + 31) / 32 * 4) as usize;
    let mut out = Vec::with_capacity(40 + rgba.len() + mask_row * size as usize);
    out.extend_from_slice(&40u32.to_le_bytes());
    out.extend_from_slice(&(size as i32).to_le_bytes());
    out.extend_from_slice(&((size * 2) as i32).to_le_bytes()); // 色データ + マスクで高さ 2 倍
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&32u16.to_le_bytes());
    out.extend_from_slice(&[0u8; 24]);
    // 色データは下の行から、BGRA の順
    for y in (0..size).rev() {
        for x in 0..size {
            let p = &rgba[((y * size + x) * 4) as usize..][..4];
            out.extend_from_slice(&[p[2], p[1], p[0], p[3]]);
        }
    }
    // 透過はアルファで表すので、マスクはすべて 0
    out.resize(out.len() + mask_row * size as usize, 0);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn alpha(rgba: &[u8], size: u32, x: u32, y: u32) -> u8 {
        rgba[((y * size + x) * 4 + 3) as usize]
    }

    #[test]
    fn app_icon_has_transparent_corners_and_opaque_centre() {
        for size in [16, 32, 256] {
            let px = render(size, Style::App);
            assert_eq!(alpha(&px, size, 0, 0), 0, "{size}px: 角は透明");
            assert_eq!(alpha(&px, size, size / 2, size / 2), 255, "{size}px: 中央は台座で不透明");
        }
    }

    #[test]
    fn glyph_is_left_right_symmetric_and_visible_at_16px() {
        let size = 16;
        let px = render(size, Style::Glyph { rgb: [255, 255, 255] });
        let mut solid = 0;
        for y in 0..size {
            for x in 0..size {
                assert_eq!(alpha(&px, size, x, y), alpha(&px, size, size - 1 - x, y), "({x},{y}) が左右対称でない");
                solid += u32::from(alpha(&px, size, x, y) > 200);
            }
        }
        assert!(solid >= 30, "16px で十分な面積が塗られていない: {solid}");
        assert_eq!(alpha(&px, size, size / 2, size - 2), 0, "カップの間は空いている");
    }

    #[test]
    fn app_glyph_is_vertically_centred_on_the_plate() {
        for size in [64u32, 256] {
            let px = render(size, Style::App);
            let white = |y: u32| (0..size).any(|x| px[((y * size + x) * 4) as usize..][..3] == [255, 255, 255]);
            let top = (0..size).find(|&y| white(y)).unwrap();
            let bottom = (0..size).rev().find(|&y| white(y)).unwrap();
            assert!((top as i32 - (size - 1 - bottom) as i32).abs() <= 1, "{size}px: 上 {top} / 下 {}", size - 1 - bottom);
        }
    }

    #[test]
    fn ico_lists_every_size() {
        let sizes = [16, 32, 256];
        let ico = build_ico(&sizes, Style::App);
        assert_eq!(&ico[..6], &[0, 0, 1, 0, 3, 0]);
        // 最後のエントリーの「オフセット + 長さ」がファイル末尾に一致する
        let last = &ico[6 + 16 * 2..6 + 16 * 3];
        let len = u32::from_le_bytes(last[8..12].try_into().unwrap()) as usize;
        let offset = u32::from_le_bytes(last[12..16].try_into().unwrap()) as usize;
        assert_eq!(offset + len, ico.len());
        assert_eq!(last[0], 0, "256px は幅 0 と書く");
    }

    /// 目で確かめる用。`cargo test -- --ignored` で target/ に .ico を書き出す。
    #[test]
    #[ignore]
    fn dump_previews() {
        let sizes = [16, 20, 24, 32, 48, 256];
        std::fs::write("target/preview-app.ico", build_ico(&sizes, Style::App)).unwrap();
        std::fs::write("target/preview-tray-light.ico", build_ico(&sizes, Style::Glyph { rgb: [255, 255, 255] })).unwrap();
        std::fs::write("target/preview-tray-dark.ico", build_ico(&sizes, Style::Glyph { rgb: [0x1A, 0x1A, 0x1A] })).unwrap();
    }
}
