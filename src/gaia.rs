//! Qualcomm GAIA V3 のフレーム（RFCOMM 上の形式）。
//!
//! ```text
//! FF 03 <長さ:u16 BE> <ベンダー:u16 BE> <コマンド:u16 BE> <ペイロード…>
//! ```
//! コマンド ID の bit7-8 が種別を表す: 要求 `id`、応答 `id|0x0100`、通知 `id|0x0080`、エラー `id|0x0180`。

pub const VENDOR_SENNHEISER: u16 = 0x0495;

/// 受け付けるペイロードの上限。実機の応答は長くても数十バイトなので、これを超える長さは壊れたデータとみなす。
const MAX_PAYLOAD: usize = 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Request,
    Notification,
    Response,
    Error,
}

#[derive(Debug, Clone)]
pub struct Frame {
    pub vendor: u16,
    pub command: u16,
    pub payload: Vec<u8>,
}

impl Frame {
    pub fn kind(&self) -> Kind {
        match self.command & 0x0180 {
            0x0000 => Kind::Request,
            0x0080 => Kind::Notification,
            0x0100 => Kind::Response,
            _ => Kind::Error,
        }
    }

    /// 種別ビットを落とした ID。応答・通知・エラーのどれでも元の要求 ID と一致する。
    pub fn base(&self) -> u16 {
        self.command & !0x0180
    }
}

pub fn encode(command: u16, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(8 + payload.len());
    out.extend_from_slice(&[0xFF, 0x03]);
    out.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    out.extend_from_slice(&VENDOR_SENNHEISER.to_be_bytes());
    out.extend_from_slice(&command.to_be_bytes());
    out.extend_from_slice(payload);
    out
}

/// 受信バイト列をためてフレーム単位に切り出す。
#[derive(Default)]
pub struct Parser {
    buf: Vec<u8>,
}

impl Parser {
    pub fn push(&mut self, data: &[u8]) -> Vec<Frame> {
        self.buf.extend_from_slice(data);
        let mut frames = Vec::new();
        loop {
            // 先頭を FF 03 にそろえる
            match self.buf.windows(2).position(|w| w == [0xFF, 0x03]) {
                Some(0) => {}
                Some(n) => {
                    self.buf.drain(..n);
                }
                None => {
                    let keep = usize::from(self.buf.last() == Some(&0xFF));
                    let cut = self.buf.len() - keep;
                    self.buf.drain(..cut);
                    break;
                }
            }
            if self.buf.len() < 8 {
                break;
            }
            let len = u16::from_be_bytes([self.buf[2], self.buf[3]]) as usize;
            if len > MAX_PAYLOAD {
                // 長さがありえない。たまたま FF 03 に見えただけなので、この 2 バイトを捨てて探し直す
                self.buf.drain(..2);
                continue;
            }
            if self.buf.len() < 8 + len {
                break;
            }
            let frame: Vec<u8> = self.buf.drain(..8 + len).collect();
            frames.push(Frame {
                vendor: u16::from_be_bytes([frame[4], frame[5]]),
                command: u16::from_be_bytes([frame[6], frame[7]]),
                payload: frame[8..].to_vec(),
            });
        }
        frames
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_request() {
        assert_eq!(encode(0x0603, &[]), [0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x06, 0x03]);
        assert_eq!(encode(0x1008, &[1]), [0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x10, 0x08, 0x01]);
    }

    #[test]
    fn parses_split_and_joined_frames() {
        let mut p = Parser::default();
        // 実機で観測した応答: バッテリー 100%、続けてベースブーストの応答と通知
        assert!(p.push(&[0xFF, 0x03, 0x00, 0x01, 0x04]).is_empty());
        let f = p.push(&[0x95, 0x07, 0x03, 0x64, 0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x11, 0x08, 0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x10, 0x89, 0x01]);
        assert_eq!(f.len(), 3);
        assert_eq!((f[0].base(), f[0].kind(), f[0].payload.as_slice()), (0x0603, Kind::Response, &[0x64][..]));
        assert_eq!((f[1].base(), f[1].kind()), (0x1008, Kind::Response));
        assert_eq!((f[2].base(), f[2].kind(), f[2].payload.as_slice()), (0x1009, Kind::Notification, &[0x01][..]));
    }

    #[test]
    fn recovers_from_a_header_with_an_absurd_length() {
        let mut p = Parser::default();
        // FF 03 に続く長さが 0xFFFF。以前はここで 64KB たまるまで後続を読めなかった
        let f = p.push(&[0xFF, 0x03, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x07, 0x03, 0x50]);
        assert_eq!(f.len(), 1);
        assert_eq!((f[0].base(), f[0].payload.as_slice()), (0x0603, &[0x50][..]));
    }

    #[test]
    fn skips_garbage_before_header() {
        let mut p = Parser::default();
        let f = p.push(&[0x00, 0x12, 0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x1B, 0x85]);
        assert_eq!(f.len(), 1);
        assert_eq!((f[0].base(), f[0].kind()), (0x1A05, Kind::Error));
    }
}
