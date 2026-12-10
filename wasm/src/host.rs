//! Safe state behind the C ABI: asset staging, the input queue (the part of
//! `ShellController` that is not AppKit) and the RGBA frame the page reads.

use crate::anim::{parse_tra, Animation};
use crate::assets::{parse_bac, parse_bmp, parse_mot, parse_tbd, Atlas, BacPart, Bitmap, Config, MotionGraph};
use crate::behavior::{changes, trick_motion, Input};
use crate::pipeline::{Assets, Pipeline};
use crate::Result;

pub const RENDERED: u32 = 1;
pub const MOVED: u32 = 2;
pub const SOUND_READY: u32 = 4;
pub const SIZE_CHANGED: u32 = 8;

const MAX_PENDING_KEYS: usize = 8;

#[derive(Default)]
struct Staged {
    parts: Option<Vec<BacPart>>,
    bitmaps: [Option<Bitmap>; 2],
    config: Option<Config>,
    motion: Option<MotionGraph>,
    animations: Vec<(String, Animation)>,
}

#[derive(Default)]
pub struct Host {
    staged: Staged,
    pipeline: Option<Pipeline>,
    input: Input,
    /// `(is trick command, ascii)`; one is delivered per tick.
    keys: Vec<(bool, u8)>,
    size_request: Option<i32>,
    sound: String,
    rgba: Vec<u8>,
}

impl Host {
    pub fn load_bac(&mut self, data: &[u8]) -> Result<()> {
        self.staged.parts = Some(parse_bac(data)?);
        Ok(())
    }

    pub fn load_bmp(&mut self, slot: u32, data: &[u8]) -> Result<()> {
        let target = self.staged.bitmaps.get_mut(slot as usize).ok_or("bmp: bad slot")?;
        *target = Some(parse_bmp(data)?);
        Ok(())
    }

    pub fn load_tbd(&mut self, data: &[u8]) -> Result<()> {
        self.staged.config = Some(parse_tbd(data)?);
        Ok(())
    }

    pub fn load_mot(&mut self, data: &[u8]) -> Result<()> {
        self.staged.motion = Some(parse_mot(data)?);
        Ok(())
    }

    pub fn load_tra(&mut self, name: &[u8], data: &[u8]) -> Result<()> {
        let name = core::str::from_utf8(name).map_err(|_| "tra: bad name")?.to_ascii_lowercase();
        let animation = parse_tra(data)?;
        crate::insert(&mut self.staged.animations, &name, animation);
        Ok(())
    }

    /// Consumes the staged assets, so a failed call needs them loaded again.
    pub fn init_engine(&mut self, size_step: i32, seed: u32, screen_w: i32, screen_h: i32) -> Result<()> {
        let staged = &mut self.staged;
        if staged.parts.is_none()
            || staged.bitmaps[0].is_none()
            || staged.config.is_none()
            || staged.motion.is_none()
        {
            return Err("init: asset missing");
        }
        let staged = std::mem::take(staged);
        let [primary, alternate] = staged.bitmaps;
        let (Some(parts), Some(primary), Some(config), Some(motion)) =
            (staged.parts, primary, staged.config, staged.motion)
        else {
            return Err("init: asset missing");
        };
        let assets = Assets {
            parts,
            atlas: Atlas::new(primary, alternate.as_ref())?,
            config,
            motion,
            animations: staged.animations,
        };
        self.pipeline = Some(Pipeline::new(assets, size_step, seed)?);
        self.input = Input {
            active: true,
            screen_width: screen_w as f64,
            screen_height: screen_h as f64,
            ..Input::default()
        };
        self.keys.clear();
        self.size_request = None;
        self.sound.clear();
        self.rgba.clear();
        Ok(())
    }

    /// Held until the next call. `drag` is the character position the drag asks for;
    /// pass a non-finite value while the button is down but the pointer has not moved.
    #[allow(clippy::too_many_arguments)]
    pub fn set_input(
        &mut self,
        now_ms: u64,
        active: bool,
        cursor: Option<(f64, f64)>,
        dragging: bool,
        drag: (f64, f64),
        screen_w: i32,
        screen_h: i32,
    ) {
        self.input = Input {
            now_ms,
            active,
            cursor,
            dragging,
            drag_position: Some(drag).filter(|d| d.0.is_finite() && d.1.is_finite()),
            screen_width: screen_w as f64,
            screen_height: screen_h as f64,
            ..Input::default()
        };
    }

    pub fn push_trick_command(&mut self, ascii: u32) {
        if let Ok(byte) = u8::try_from(ascii) {
            if trick_motion(byte).is_some() {
                self.enqueue((true, byte));
            }
        }
    }

    pub fn push_char(&mut self, ascii: u32) {
        if (0x20..0x80).contains(&ascii) {
            self.enqueue((false, ascii as u8));
        }
    }

    fn enqueue(&mut self, key: (bool, u8)) {
        if self.keys.len() < MAX_PENDING_KEYS {
            self.keys.push(key);
        }
    }

    pub fn request_size_step(&mut self, step: i32) {
        self.size_request = Some(step.clamp(1, 5));
    }

    pub fn step(&mut self) -> u32 {
        let Some(pipeline) = self.pipeline.as_mut() else { return 0 };
        let mut input = self.input;
        if !self.keys.is_empty() {
            let (is_command, byte) = self.keys.remove(0);
            if is_command {
                input.command = byte;
            } else {
                input.key = byte;
            }
        }
        if let Some(step) = self.size_request.take() {
            input.size_delta = step - pipeline.engine.size_step;
        }

        let mut tick = pipeline.step(&input);
        let mut flags = 0;
        if tick.rendered {
            flags |= RENDERED;
            let sprite = &pipeline.sprite;
            self.rgba.clear();
            self.rgba.resize(sprite.indices.len() * 4, 0);
            for (out, &index) in self.rgba.chunks_exact_mut(4).zip(&sprite.indices) {
                if index != 0 {
                    let [r, g, b] = pipeline.rasterizer.palette[index as usize];
                    out.copy_from_slice(&[r, g, b, 255]);
                }
            }
        }
        if tick.moved {
            flags |= MOVED;
        }
        // Native playback has one slot: each new sound cuts off the previous one, so only
        // the last sound of a tick is ever audible.
        match tick.sounds.pop() {
            Some(sound) => {
                self.sound = sound;
                flags |= SOUND_READY;
            }
            None => self.sound.clear(),
        }
        if tick.changes & changes::SIZE != 0 {
            flags |= SIZE_CHANGED;
        }
        flags
    }

    pub fn pipeline(&self) -> Option<&Pipeline> {
        self.pipeline.as_ref()
    }

    pub fn sprite_rgba(&self) -> &[u8] {
        &self.rgba
    }

    pub fn sprite_size(&self) -> (i32, i32) {
        self.pipeline.as_ref().map_or((0, 0), |p| (p.sprite.width as i32, p.sprite.height as i32))
    }

    pub fn sprite_origin(&self) -> (i32, i32) {
        let clamp = |v: i64| v.clamp(i32::MIN as i64, i32::MAX as i64) as i32;
        self.pipeline.as_ref().map_or((0, 0), |p| (clamp(p.origin.0), clamp(p.origin.1)))
    }

    pub fn character(&self) -> (f64, f64) {
        self.pipeline.as_ref().map_or((0.0, 0.0), |p| (p.engine.motion.x, p.engine.motion.y))
    }

    pub fn hit_test(&self, x: i32, y: i32) -> bool {
        let (width, height) = self.sprite_size();
        x >= 0 && x < width && y >= 0 && y < height && {
            let i = (y as usize * width as usize + x as usize) * 4 + 3;
            self.rgba.get(i).is_some_and(|&a| a != 0)
        }
    }

    pub fn size_step(&self) -> i32 {
        self.pipeline.as_ref().map_or(0, |p| p.engine.size_step)
    }

    /// The last sound of the most recent tick, empty if it had none.
    pub fn sound(&self) -> &str {
        &self.sound
    }
}
