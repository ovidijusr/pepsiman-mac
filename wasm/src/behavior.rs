//! `MSVCRandom`, `Sensors`, `Behaviors`, `PepsiBehaviorEngine`.

use std::f64::consts::PI;

use crate::assets::MotionGraph;
use crate::motion::MotionController;
use crate::render::SCALES;
use crate::Result;

// MARK: - MSVCRandom

/// MSVC CRT `rand` (00412c40). One instance is shared by every call site so that the
/// call order replays exactly.
pub struct MsvcRandom {
    state: u32,
}

impl MsvcRandom {
    pub fn new(seed: u32) -> MsvcRandom {
        MsvcRandom { state: seed }
    }

    pub fn next(&mut self) -> i32 {
        self.state = self.state.wrapping_mul(214013).wrapping_add(2531011);
        ((self.state >> 16) & 0x7fff) as i32
    }

    /// `rand() / 32767`, in 0...1.
    fn unit(&mut self) -> f64 {
        self.next() as f64 / 32767.0
    }
}

// MARK: - Sensors

#[derive(Clone, Copy, Default)]
struct Point {
    x: i64,
    y: i64,
}

/// The "mouse" sensor (004079a0). It follows the target point, not the raw mouse.
#[derive(Default)]
struct TargetSensor {
    p0: Point,
    p1: Point,
    p2: Point,
    acc_x: i64,
    acc_y: i64,
    /// Manhattan movement of the target over the last two ticks.
    movement: i64,
    /// Distance in units of `base_speed * scale`.
    distance: f64,
    /// Positive when the target is clockwise from the heading.
    angle: f64,
}

impl TargetSensor {
    fn update(&mut self, target: Point, motion: &mut MotionController, scale: f64) {
        let diff = |a: i64, b: i64| a.wrapping_sub(b).wrapping_abs();
        self.acc_x = self.acc_x.wrapping_sub(diff(self.p1.x, self.p2.x));
        self.acc_y = self.acc_y.wrapping_sub(diff(self.p1.y, self.p2.y));
        self.p2 = self.p1;
        self.p1 = self.p0;
        self.p0 = target;
        self.acc_x = self.acc_x.wrapping_add(diff(self.p0.x, self.p1.x));
        self.acc_y = self.acc_y.wrapping_add(diff(self.p0.y, self.p1.y));
        self.movement = self.acc_x.wrapping_add(self.acc_y);

        // RelToPoint (0040a0f0), including its once-per-tick wrap of the heading.
        let dx = self.p0.x as f64 - motion.x;
        let dy = (self.p0.y as f64 - motion.y) * 1.6666666666666665;
        if motion.heading > 2.0 * PI {
            motion.heading -= 2.0 * PI;
        } else if motion.heading < 0.0 {
            motion.heading += 2.0 * PI;
        }
        let d = (dx * dx + dy * dy).sqrt();
        if d <= 0.0 {
            self.angle = 0.0;
        } else {
            let mut relative = (PI - (dx / d).atan2(dy / d)) - motion.heading;
            if relative > 0.0 {
                if relative >= PI {
                    relative -= 2.0 * PI;
                }
            } else if relative <= -PI {
                relative += 2.0 * PI;
            }
            self.angle = relative;
        }
        self.distance = d / (motion.base_speed * scale);
    }
}

// MARK: - Behaviors

#[derive(Clone, Copy, PartialEq)]
pub enum BehaviorKind {
    Approach,
    Rest,
    Stand,
    Tricks,
}

#[derive(Default)]
struct Approach {
    desire: f64,
}

impl Approach {
    fn evaluate(&mut self, target: &TargetSensor) -> f64 {
        if self.desire == -1.0 {
            return 0.0;
        }
        if target.movement == 0 {
            if self.desire > 0.0 {
                self.desire -= 0.005;
            }
        } else if target.movement <= 90 || target.distance <= 750.0 {
            self.desire = 0.9;
        } else {
            self.desire = 1.0;
        }
        if target.distance < 50.0 {
            self.desire = 0.0;
        }
        self.desire
    }

    fn execute(&self, target: &TargetSensor, motion: &mut MotionController) {
        let angle = target.angle;
        if angle.abs() > 0.5235987755982988 {
            motion.request(if angle > 0.0 { "ac15" } else { "ac14" }, 0.0);
            return;
        }
        let steer = (angle / 60.0).max(-0.017453292519943295).min(0.017453292519943295);
        if motion.name() == "ac10" {
            if target.distance > 200.0 {
                motion.request("ac10", 2.0 * steer);
            } else {
                motion.request("ac16", 0.0);
            }
        } else if self.desire == 1.0 && angle.abs() < 0.3490658503988659 {
            motion.request("ac10", 2.0 * steer);
        } else {
            motion.request("ac11", steer);
        }
    }
}

#[derive(Default)]
struct Rest {
    stamp: u32,
    rest_motion: &'static str,
}

fn is_idle(previous: Option<BehaviorKind>) -> bool {
    matches!(previous, Some(BehaviorKind::Stand | BehaviorKind::Tricks))
}

impl Rest {
    /// ElapsedMs (004102c0), with its u32 wrap quirk.
    fn elapsed(&self, now: u32) -> u32 {
        now.wrapping_sub(self.stamp).wrapping_sub((now < self.stamp) as u32)
    }

    fn evaluate(&mut self, previous: Option<BehaviorKind>, now: u32, random: &mut MsvcRandom) -> f64 {
        if is_idle(previous) {
            let threshold = (random.unit() - 0.5) * 2000.0 + 20000.0;
            return if self.elapsed(now) as f64 > threshold { 0.002 } else { 0.0 };
        }
        if previous == Some(BehaviorKind::Rest) {
            return 0.002;
        }
        self.stamp = now;
        0.0
    }

    fn execute(
        &mut self,
        previous: Option<BehaviorKind>,
        now: u32,
        random: &mut MsvcRandom,
        motion: &mut MotionController,
    ) {
        if is_idle(previous) {
            self.rest_motion = if random.unit() <= 0.5 { "ac18" } else { "ac17" };
            motion.request(self.rest_motion, 0.0);
        } else if motion.name() != self.rest_motion {
            motion.request(self.rest_motion, 0.0);
            self.stamp = now;
            random.next(); // written to a global that is never read, but it advances the RNG
        }
    }
}

/// Trick keys and the motion each one requests.
pub fn trick_motion(key: u8) -> Option<&'static str> {
    Some(match key {
        b's' => "ac8",
        b't' => "ac2",
        b'b' => "ac3",
        b'h' => "ac5",
        b'k' => "ac1",
        b'w' => "ac7",
        b'm' => "ac4",
        b'v' => "ac6",
        b'c' => "ac9",
        _ => return None,
    })
}

#[derive(Default)]
struct Tricks {
    desire: f64,
    key: u8,
}

impl Tricks {
    fn evaluate(&mut self, pressed: u8) -> f64 {
        if pressed != 0 {
            self.key = pressed;
            self.desire = 0.3;
        } else {
            self.desire = (self.desire - 0.0025).max(0.0);
        }
        self.desire
    }

    fn execute(&self, motion: &mut MotionController) {
        motion.request(trick_motion(self.key).unwrap_or(""), 0.0);
    }

    fn motion_ended(&mut self, name: &str) {
        if b"stbhkwmvc".iter().any(|&k| trick_motion(k) == Some(name)) {
            self.desire = 0.0;
        }
    }
}

// MARK: - Engine

/// What differs from the previously presented tick.
pub mod changes {
    pub const POSE: u8 = 1;
    pub const ANCHOR: u8 = 2;
    pub const TEXTURE: u8 = 4;
    pub const SIZE: u8 = 8;
}

/// One tick's input. Coordinates are desktop pixels, top-left origin, y down.
#[derive(Clone, Copy, Default)]
pub struct Input {
    pub now_ms: u64,
    /// Active mode chases the cursor; inactive wanders.
    pub active: bool,
    pub cursor: Option<(f64, f64)>,
    pub dragging: bool,
    pub drag_position: Option<(f64, f64)>,
    /// A trick command (menu item or plain accelerator key), 0 for none.
    pub command: u8,
    /// An ordinary printable key, 0 for none.
    pub key: u8,
    pub size_delta: i32,
    pub screen_width: f64,
    pub screen_height: f64,
}

#[derive(PartialEq)]
struct Presented {
    state: String,
    frame: f64,
    blend_serial: u64,
    yaw: f32,
    x: i64,
    y: i64,
    texture: i32,
    size_step: i32,
}

#[derive(Default)]
pub struct Tick {
    /// Bits of [`changes`].
    pub changes: u8,
    /// Sounds in the order they were started.
    pub sounds: Vec<String>,
}

/// The whole behaviour layer. One `step` is one original tick; no delta time enters it.
pub struct Engine {
    pub motion: MotionController,
    pub random: MsvcRandom,
    pub size_step: i32,
    pub active_behavior: Option<BehaviorKind>,

    target: Point,
    wander_countdown: i64,
    sensor: TargetSensor,
    approach: Approach,
    rest: Rest,
    tricks: Tricks,
    last_key: u8,
    last_drag: Option<(f64, f64)>,
    presented: Option<Presented>,
}

impl Engine {
    pub fn new(
        graph: &MotionGraph,
        frame_count: impl Fn(&str) -> Option<i32>,
        base_speed: f64,
        size_step: i32,
        seed: u32,
    ) -> Result<Engine> {
        let size_step = size_step.clamp(1, 5);
        let scale = SCALES[(size_step - 1) as usize];
        Ok(Engine {
            motion: MotionController::new(graph, frame_count, base_speed, scale)?,
            random: MsvcRandom::new(seed),
            size_step,
            active_behavior: None,
            target: Point::default(),
            wander_countdown: 200,
            sensor: TargetSensor::default(),
            approach: Approach::default(),
            rest: Rest::default(),
            tricks: Tricks::default(),
            last_key: 0,
            last_drag: None,
            presented: None,
        })
    }

    pub fn scale(&self) -> f64 {
        SCALES[(self.size_step - 1) as usize]
    }

    pub fn step(&mut self, input: &Input) -> Tick {
        let mut tick = Tick::default();
        if self.presented.is_none() {
            tick.sounds.push("start".to_owned());
        }

        // Messages that the original handles between two ticks.
        self.size_step = (self.size_step + input.size_delta.clamp(-5, 5)).clamp(1, 5);
        self.handle_keys(input, &mut tick.sounds);
        self.drag(input);

        self.update_target(input);
        let key = std::mem::take(&mut self.last_key);
        let scale = self.scale();
        self.sensor.update(self.target, &mut self.motion, scale);
        self.select(key, input.now_ms as u32);

        let ends = self.motion.step(scale, input.screen_width, input.screen_height, &mut tick.sounds);
        for end in ends {
            self.tricks.motion_ended(&end.name);
            if end.loops_onto_itself && self.approach.desire < 0.0 {
                self.approach.desire = 0.0;
            }
        }

        tick.changes = self.present();
        tick
    }

    /// A trick command also plays `pusyu` and disables Approach.
    fn handle_keys(&mut self, input: &Input, sounds: &mut Vec<String>) {
        let command = Some(input.command).filter(|&c| trick_motion(c).is_some());
        if (0x20..0x80).contains(&input.key) {
            self.last_key = input.key;
            if input.key == b'j' && command.is_none() {
                self.random.next();
            }
        }
        if let Some(command) = command {
            sounds.push("pusyu".to_owned());
            self.last_key = command;
            self.approach.desire = -1.0;
        }
    }

    /// A drag writes the position only when the mouse moves; walking continues in between.
    fn drag(&mut self, input: &Input) {
        if !input.dragging {
            self.last_drag = None;
            return;
        }
        if let Some(position) = input.drag_position {
            if Some(position) != self.last_drag {
                self.motion.x = position.0;
                self.motion.y = position.1;
                self.last_drag = Some(position);
            }
        }
    }

    /// UpdateTargetPoint (00410360).
    fn update_target(&mut self, input: &Input) {
        let width = input.screen_width;
        let height = input.screen_height;
        if input.active {
            if let Some((x, y)) = input.cursor {
                self.target = Point { x: x as i64, y: y as i64 };
            }
            self.wander_countdown = 200;
        } else {
            let old = self.wander_countdown;
            self.wander_countdown -= 1;
            if old == 0 {
                self.target.x = (self.random.next() as f64 * width / 32767.0) as i64;
                self.target.y = (self.random.next() as f64 * height / 32767.0) as i64;
                self.wander_countdown = (self.random.next() as f64 * (500.0 / 32767.0) + 1.0) as i64;
            }
        }
        let margin_x = self.scale() * 10.0;
        let margin_y = self.scale() * 5.0;
        if (self.target.x as f64) < margin_x {
            self.target.x = margin_x as i64;
        }
        if (self.target.y as f64) < margin_y {
            self.target.y = margin_y as i64;
        }
        if self.target.x as f64 > width - margin_x {
            self.target.x = (width - margin_x) as i64;
        }
        if self.target.y as f64 > height - margin_y {
            self.target.y = (height - margin_y) as i64;
        }
    }

    /// Select (0040b400). Every behaviour is evaluated each tick for its side effects;
    /// ties keep the earlier one.
    fn select(&mut self, key: u8, now: u32) {
        use BehaviorKind::*;
        let previous = self.active_behavior;
        let scores = [
            (Approach, self.approach.evaluate(&self.sensor)),
            (Rest, self.rest.evaluate(previous, now, &mut self.random)),
            (Stand, 0.001),
            (Tricks, self.tricks.evaluate(key)),
        ];
        let mut best = None;
        let mut best_score = 0.0;
        for (kind, score) in scores {
            if score > best_score {
                best = Some(kind);
                best_score = score;
            }
        }
        let Some(best) = best else { return };
        match best {
            Approach => self.approach.execute(&self.sensor, &mut self.motion),
            Rest => self.rest.execute(previous, now, &mut self.random, &mut self.motion),
            Stand => self.motion.request("ac16", 0.0),
            Tricks => self.tricks.execute(&mut self.motion),
        }
        self.active_behavior = Some(best);
    }

    fn present(&mut self) -> u8 {
        let motion = &self.motion;
        // `ac9` (the can) is static, so a frame advance alone needs no redraw.
        let next = Presented {
            state: motion.name().to_owned(),
            frame: if motion.name() == "ac9" { 0.0 } else { motion.frame },
            blend_serial: motion.blend.as_ref().map_or(0, |b| b.serial),
            yaw: motion.heading as f32,
            x: motion.x as i64,
            y: motion.y as i64,
            texture: motion.texture_index,
            size_step: self.size_step,
        };
        let mut bits = 0;
        match &self.presented {
            None => bits = changes::POSE | changes::ANCHOR | changes::TEXTURE | changes::SIZE,
            Some(old) => {
                if old.size_step != next.size_step {
                    bits |= changes::SIZE;
                }
                if old.texture != next.texture {
                    bits |= changes::TEXTURE;
                }
                if old.state != next.state
                    || old.frame != next.frame
                    || old.blend_serial != next.blend_serial
                    || old.yaw != next.yaw
                {
                    bits |= changes::POSE;
                }
                if old.x != next.x || old.y != next.y {
                    bits |= changes::ANCHOR;
                }
            }
        }
        self.presented = Some(next);
        bits
    }
}
