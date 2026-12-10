//! `BACLoader`, `BMPLoader`, `TBDLoader`, `MOTLoader`.

use crate::Result;

/// Bounds-checked little-endian cursor over a whole file.
pub(crate) struct Reader<'a> {
    pub bytes: &'a [u8],
    pub offset: usize,
}

impl<'a> Reader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        Reader { bytes, offset: 0 }
    }

    pub fn read(&mut self, count: usize) -> Result<&'a [u8]> {
        let end = self.offset.checked_add(count).ok_or("truncated")?;
        let slice = self.bytes.get(self.offset..end).ok_or("truncated")?;
        self.offset = end;
        Ok(slice)
    }

    pub fn u8(&mut self) -> Result<u8> {
        Ok(self.read(1)?[0])
    }

    pub fn u16(&mut self) -> Result<u16> {
        let b = self.read(2)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    }

    pub fn u32(&mut self) -> Result<u32> {
        let b = self.read(4)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub fn i16(&mut self) -> Result<i16> {
        Ok(self.u16()? as i16)
    }

    pub fn i32(&mut self) -> Result<i32> {
        Ok(self.u32()? as i32)
    }

    pub fn f32(&mut self) -> Result<f32> {
        Ok(f32::from_bits(self.u32()?))
    }

    /// Skips a NUL-terminated string. Part names are never used.
    pub fn skip_c_string(&mut self) -> Result<()> {
        let rest = self.bytes.get(self.offset..).ok_or("truncated")?;
        let end = rest.iter().position(|&b| b == 0).ok_or("unterminated string")?;
        self.offset += end + 1;
        Ok(())
    }
}

// MARK: - BAC

pub const MAGIC: u32 = 0x1234_567a;

pub struct BacPart {
    /// Tree marker: has child.
    pub flag0: u8,
    /// Tree marker: has next sibling.
    pub flag1: u8,
    pub vertices: Vec<[f32; 3]>,
    pub faces: Vec<BacFace>,
}

#[derive(Clone, Copy, Default)]
pub struct BacCorner {
    pub vertex_index: u16,
    pub u: u16,
    pub v: u16,
}

pub struct BacFace {
    /// 3 or 4.
    pub count: usize,
    pub corners: [BacCorner; 4],
    pub material: u16,
}

pub fn parse_bac(data: &[u8]) -> Result<Vec<BacPart>> {
    const BLOCK_HEADER: u64 = 32;
    let mut r = Reader::new(data);
    let mut header = [0u32; 7];
    for word in &mut header {
        *word = r.u32()?;
    }
    if header[0] != MAGIC {
        return Err("bac: bad magic");
    }
    let part_count = header[4];
    let data_start = header[6] as u64;
    if header[5] as usize != r.offset {
        return Err("bac: unexpected table offset");
    }

    let mut table = Vec::new();
    for _ in 0..part_count {
        let word = r.u32()?;
        let flag0 = r.u8()?;
        let flag1 = r.u8()?;
        r.skip_c_string()?;
        table.push((word, flag0, flag1));
    }
    if r.offset as u64 != data_start {
        return Err("bac: name table does not end at data offset");
    }

    let mut parts = Vec::new();
    for (word, flag0, flag1) in table {
        // Blocks are contiguous, so each one must start where the previous ended.
        if r.offset as u64 != data_start + word as u64 {
            return Err("bac: block offset mismatch");
        }
        let mut words = [0u32; 8];
        for w in &mut words {
            *w = r.u32()?;
        }
        let vertex_count = words[5];
        let face_count = words[7];
        if !(words[0] == MAGIC
            && words[1] == 0
            && words[2] == 0
            && words[3] == 0
            && words[4] as u64 == BLOCK_HEADER
            && words[6] as u64 == BLOCK_HEADER + 12 * vertex_count as u64)
        {
            return Err("bac: bad block header");
        }

        let mut vertices = Vec::new();
        for _ in 0..vertex_count {
            vertices.push([r.f32()?, r.f32()?, r.f32()?]);
        }

        let mut faces = Vec::new();
        for _ in 0..face_count {
            let count = r.u16()? as usize;
            if count != 3 && count != 4 {
                return Err("bac: bad corner count");
            }
            let material = r.u16()?;
            let mut corners = [BacCorner::default(); 4];
            for corner in corners.iter_mut().take(count) {
                *corner = BacCorner { vertex_index: r.u16()?, u: r.u16()?, v: r.u16()? };
                if corner.vertex_index as u32 >= vertex_count {
                    return Err("bac: vertex index out of range");
                }
            }
            faces.push(BacFace { count, corners, material });
        }
        parts.push(BacPart { flag0, flag1, vertices, faces });
    }
    if r.offset != data.len() {
        return Err("bac: trailing bytes");
    }
    Ok(parts)
}

// MARK: - BMP

/// An uncompressed 8-bit bitmap in top-down row order.
pub struct Bitmap {
    pub width: usize,
    pub height: usize,
    /// RGB, padded to 256 entries.
    pub palette: [[u8; 3]; 256],
    pub pixels: Vec<u8>,
}

pub fn parse_bmp(data: &[u8]) -> Result<Bitmap> {
    let mut r = Reader::new(data);
    if r.read(2)? != b"BM" {
        return Err("bmp: not a BMP");
    }
    r.read(8)?; // file size, reserved
    let pixel_offset = r.u32()? as usize;
    if r.u32()? != 40 {
        return Err("bmp: expected BITMAPINFOHEADER");
    }
    let width = r.i32()?;
    let signed_height = r.i32()?;
    let planes = r.u16()?;
    let bits = r.u16()?;
    let compression = r.u32()?;
    if planes != 1 || bits != 8 || compression != 0 {
        return Err("bmp: expected uncompressed 8-bit");
    }
    let height = signed_height.unsigned_abs();
    if !(1..=8192).contains(&width) || !(1..=8192).contains(&height) {
        return Err("bmp: implausible size");
    }
    let (width, height) = (width as usize, height as usize);
    r.read(12)?; // image size, resolution
    let used = r.u32()? as usize;
    r.u32()?; // important colours
    let color_count = if used == 0 { 256 } else { used };
    if color_count > 256 {
        return Err("bmp: palette too large");
    }

    let mut palette = [[0u8; 3]; 256];
    for entry in palette.iter_mut().take(color_count) {
        let q = r.read(4)?;
        *entry = [q[2], q[1], q[0]];
    }

    if pixel_offset < r.offset {
        return Err("bmp: pixel data overlaps palette");
    }
    r.offset = pixel_offset;
    let stride = (width + 3) & !3;
    let raw = r.read(stride * height)?;

    let mut pixels = Vec::with_capacity(width * height);
    for y in 0..height {
        let file_row = if signed_height > 0 { height - 1 - y } else { y };
        pixels.extend_from_slice(&raw[file_row * stride..][..width]);
    }
    if pixels.iter().any(|&p| p as usize >= color_count) {
        return Err("bmp: pixel index outside palette");
    }
    Ok(Bitmap { width, height, palette, pixels })
}

/// The primary texture plus the pixels the alternate expression changes.
pub struct Atlas {
    pub base: Bitmap,
    /// `(pixel offset, alternate index)`. The Swift loader groups the same pixels into
    /// rectangles; a flat list gives identical texels with less code.
    pub alternate: Vec<(u32, u8)>,
}

impl Atlas {
    pub fn new(base: Bitmap, alternate: Option<&Bitmap>) -> Result<Atlas> {
        let mut diff = Vec::new();
        if let Some(other) = alternate {
            if other.width != base.width || other.height != base.height || other.palette != base.palette {
                return Err("bmp: size or palette differs from primary");
            }
            for (i, (&a, &b)) in base.pixels.iter().zip(&other.pixels).enumerate() {
                if a != b {
                    diff.push((i as u32, b));
                }
            }
        }
        Ok(Atlas { base, alternate: diff })
    }
}

// MARK: - Text files

/// Lines split like Swift's `isNewline` for the ASCII range (CRLF is one break).
fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line))
        .flat_map(|line| line.split('\r'))
}

// MARK: - TBD

/// The values the core uses out of `blue pepsi.tbd`.
#[derive(Clone, Copy)]
pub struct Config {
    pub base_speed: f64,
    pub y_offset: i32,
}

pub fn parse_tbd(data: &[u8]) -> Result<Config> {
    // Only ASCII matters; anything else (Shift-JIS) can only sit in values we ignore.
    let text = String::from_utf8_lossy(data);
    let mut section = String::new();
    let mut values: Vec<(String, String)> = Vec::new();
    for raw in lines(&text) {
        let line = raw.trim();
        if line.is_empty() || line.starts_with(';') {
            continue;
        }
        if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            section = name.to_owned();
            continue;
        }
        let (key, value) = line.split_once('=').ok_or("tbd: line without '='")?;
        if section == "Settings" {
            crate::insert(&mut values, key.trim(), value.trim().to_owned());
        }
    }

    let string = |key: &str| -> Result<&str> {
        match crate::find(&values, key) {
            Some(v) if !v.is_empty() => Ok(v),
            _ => Err("tbd: missing key"),
        }
    };
    let base_speed = string("BaseSpeed")?.parse().map_err(|_| "tbd: bad BaseSpeed")?;
    let y_offset = string("YOffset")?.parse().map_err(|_| "tbd: bad YOffset")?;
    for key in ["Path", "Body", "Texture", "MotorFile"] {
        string(key)?;
    }
    Ok(Config { base_speed, y_offset })
}

// MARK: - MOT

pub struct MotionGraph {
    pub base_speed: f64,
    pub y_offset: i32,
    pub states: Vec<(String, MotionState)>,
}

pub struct MotionState {
    /// One entry per header line (tokens joined by one space).
    pub raw_header: Vec<String>,
    pub transitions: Vec<Transition>,
}

pub struct Transition {
    pub to: String,
    pub raw_mode: String,
    pub bridge: Option<String>,
}

pub fn parse_mot(data: &[u8]) -> Result<MotionGraph> {
    let text = String::from_utf8_lossy(data);
    let mut all = lines(&text);
    let first: Vec<&str> = all.next().unwrap_or("").split_whitespace().collect();
    if first.len() != 3 || first[0] != "#" {
        return Err("mot: expected '# <baseSpeed> <yOffset>'");
    }
    let base_speed: f64 = first[1].parse().map_err(|_| "mot: bad base speed")?;
    let y_offset: i32 = first[2].parse().map_err(|_| "mot: bad y offset")?;

    let mut states: Vec<(String, MotionState)> = Vec::new();
    let mut current: Option<(String, MotionState)> = None;
    let mut header_closed = false;

    fn finish(
        states: &mut Vec<(String, MotionState)>,
        current: Option<(String, MotionState)>,
        header_closed: bool,
    ) -> Result<()> {
        let Some((name, state)) = current else { return Ok(()) };
        if !header_closed {
            return Err("mot: header has no closing clip name");
        }
        if crate::find(states, &name).is_some() {
            return Err("mot: duplicate state");
        }
        states.push((name, state));
        Ok(())
    }

    for line in all {
        let code = line.split('#').next().unwrap_or("");
        let tokens: Vec<&str> = code.split_whitespace().collect();
        if tokens.is_empty() {
            continue;
        }
        if line.chars().next().is_some_and(|c| !c.is_whitespace()) {
            finish(&mut states, current.take(), header_closed)?;
            if tokens.len() != 1 {
                return Err("mot: bad state line");
            }
            current = Some((
                tokens[0].to_owned(),
                MotionState { raw_header: Vec::new(), transitions: Vec::new() },
            ));
            header_closed = false;
        } else if let Some((_, state)) = current.as_mut() {
            if !header_closed {
                state.raw_header.push(tokens.join(" "));
                header_closed =
                    tokens.len() == 1 && tokens[0].chars().next().is_some_and(char::is_alphabetic);
            } else {
                if tokens.len() < 2 {
                    return Err("mot: transition needs a target and a mode");
                }
                if tokens.iter().skip(3).any(|t| t.parse::<i64>().is_err()) {
                    return Err("mot: non-integer parameter");
                }
                state.transitions.push(Transition {
                    to: tokens[0].to_owned(),
                    raw_mode: tokens[1].to_owned(),
                    bridge: tokens.get(2).map(|t| (*t).to_owned()),
                });
            }
        } else {
            return Err("mot: indented line before the first state");
        }
    }
    finish(&mut states, current.take(), header_closed)?;
    Ok(MotionGraph { base_speed, y_offset, states })
}
