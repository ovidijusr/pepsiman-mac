//! `MotionController`: the `figure.mot` state machine and its three-sub-step clock.
//! All clock values are f64, accumulated by repeated addition.

use std::f64::consts::PI;
use std::rc::Rc;

use crate::assets::{MotionGraph, MotionState};
use crate::Result;

pub const INTERPOLATION: &str = "Interpolation";
const SUB_STEPS: i32 = 3;

/// What the pose source needs to rebuild the "Interpolation" motion.
pub struct Blend {
    pub source: String,
    pub source_frame: f32,
    pub target: String,
    pub target_frame: f32,
    pub length: i32,
    /// Distinguishes consecutive blends that happen to share every other field.
    pub serial: u64,
}

#[derive(Clone)]
struct Transition {
    ticks: i32,
    target: String,
    phase_synced: bool,
}

struct Motion {
    name: String,
    speed_start: f64,
    speed_end: f64,
    turn_start: f64,
    turn_end: f64,
    max_turn: f64,
    rate: f64,
    sound_delay: f64,
    sound: Option<String>,
    /// `(frame, texture)`.
    texture_events: Vec<(i32, i32)>,
    next: String,
    next_start: f64,
    last_frame: i32,
    transitions: Vec<(String, Transition)>,
}

pub struct CycleEnd {
    pub name: String,
    pub loops_onto_itself: bool,
}

pub struct MotionController {
    motions: Vec<(String, Rc<Motion>)>,
    pub base_speed: f64,
    current: Rc<Motion>,
    pub blend: Option<Blend>,
    blend_serial: u64,

    pub x: f64,
    pub y: f64,
    pub heading: f64,
    pub frame: f64,
    pub texture_index: i32,

    speed: f64,
    turn: f64,
    d_speed: f64,
    d_turn: f64,
    steer: f64,
    sound_countdown: f64,
    texture_countdown: f64,
    pending_texture: i32,
}

const TEXTURE_COUNT: i32 = 2;

fn parse_motion(name: &str, state: &MotionState, last_frame: i32) -> Result<Motion> {
    const BAD: &str = "motion: bad header";
    // Line breaks in the header carry no meaning (behavior.md §2.2), so flatten first.
    let tokens: Vec<&str> = state.raw_header.iter().flat_map(|l| l.split(' ')).filter(|t| !t.is_empty()).collect();
    if tokens.len() < 8 || tokens.len() % 2 != 0 {
        return Err(BAD);
    }
    let mut n = [0f64; 6];
    for (value, token) in n.iter_mut().zip(&tokens) {
        *value = token.parse().map_err(|_| BAD)?;
    }
    if !(n[5] > 0.0) {
        return Err(BAD);
    }

    let mut sound = None;
    let mut sound_delay = 0.0;
    if tokens[6] != "-" {
        sound_delay = tokens[6].parse().map_err(|_| BAD)?;
        sound = Some(name.to_lowercase());
    }

    let mut texture_events = Vec::new();
    for i in (7..tokens.len() - 1).step_by(2) {
        let frame = tokens[i].parse().map_err(|_| BAD)?;
        let texture = tokens[i + 1].parse().map_err(|_| BAD)?;
        texture_events.push((frame, texture));
    }

    let mut transitions = Vec::new();
    for t in state.transitions.iter().filter(|t| t.raw_mode != "-") {
        let ticks: i32 = t.raw_mode.parse().map_err(|_| BAD)?; // "+2" parses as 2
        if ticks > 10_000 {
            return Err(BAD);
        }
        let entry = Transition {
            ticks,
            target: t.bridge.clone().unwrap_or_else(|| t.to.clone()),
            phase_synced: t.raw_mode.starts_with('+'),
        };
        crate::insert(&mut transitions, &t.to, entry);
    }

    Ok(Motion {
        name: name.to_owned(),
        speed_start: n[0],
        speed_end: n[1],
        turn_start: n[2],
        turn_end: n[3],
        max_turn: n[4],
        rate: n[5],
        sound_delay,
        sound,
        texture_events,
        next: tokens[tokens.len() - 1].to_owned(),
        next_start: 0.0,
        last_frame,
        transitions,
    })
}

impl MotionController {
    /// `frame_count` is the `.TRA` header frame count per motion name.
    pub fn new(
        graph: &MotionGraph,
        frame_count: impl Fn(&str) -> Option<i32>,
        base_speed: f64,
        scale: f64,
    ) -> Result<MotionController> {
        let mut motions = Vec::with_capacity(graph.states.len());
        for (name, state) in &graph.states {
            let count = frame_count(name).filter(|&c| c > 1).ok_or("motion: missing frame count")?;
            motions.push((name.clone(), Rc::new(parse_motion(name, state, count - 1)?)));
        }
        for (_, motion) in &motions {
            let targets = std::iter::once(&motion.next).chain(motion.transitions.iter().map(|(_, t)| &t.target));
            for target in targets {
                if crate::find(&motions, target).is_none() {
                    return Err("motion: unknown target");
                }
            }
        }
        let idle = crate::find(&motions, "ac16").cloned().ok_or("motion: no ac16")?;

        let mut controller = MotionController {
            motions,
            base_speed,
            current: idle.clone(),
            blend: None,
            blend_serial: 0,
            x: 100.0 * scale,
            y: 100.0 * scale,
            heading: PI / 2.0,
            frame: 0.0,
            texture_index: 0,
            speed: 0.0,
            turn: 0.0,
            d_speed: 0.0,
            d_turn: 0.0,
            steer: 0.0,
            sound_countdown: 0.0,
            texture_countdown: -1.0,
            pending_texture: 0,
        };
        controller.set(idle, 0.0);
        Ok(controller)
    }

    pub fn name(&self) -> &str {
        &self.current.name
    }

    fn set_texture(&mut self, index: i32) {
        if (0..TEXTURE_COUNT).contains(&index) {
            self.texture_index = index;
        }
    }

    /// SetMotion (0040a230).
    fn set(&mut self, motion: Rc<Motion>, start: f64) {
        self.current = motion.clone();
        if motion.name != INTERPOLATION {
            self.blend = None;
        }
        self.frame = start;
        let steps = motion.last_frame as f64 / motion.rate;
        self.d_speed = (motion.speed_end - motion.speed_start) / steps;
        self.d_turn = (motion.turn_end - motion.turn_start) / steps;
        self.speed = (start / motion.rate) * self.d_speed + motion.speed_start;
        self.turn = (start / motion.rate) * self.d_turn + motion.turn_start;
        self.sound_countdown = motion.sound_delay;
        self.texture_countdown = -1.0;
        let mut passed = -1;
        for &(frame, texture) in &motion.texture_events {
            if start < frame as f64 {
                self.texture_countdown = frame as f64 - start;
                self.pending_texture = texture;
                break;
            }
            passed = texture;
        }
        if passed >= 0 {
            self.set_texture(passed);
        }
    }

    /// RequestMotion (00409ef0). A blend has no transitions, so it cannot be interrupted.
    pub fn request(&mut self, name: &str, steer: f64) {
        self.transition(name);
        self.steer = steer;
    }

    fn transition(&mut self, name: &str) {
        let Some(entry) = crate::find(&self.current.transitions, name).cloned() else { return };
        let Some(target) = crate::find(&self.motions, &entry.target).cloned() else { return };
        if entry.ticks <= 0 {
            self.set(target, 0.0);
            return;
        }
        let length = entry.ticks * SUB_STEPS;
        let mut target_frame = 0.0;
        let mut speed_end = target.speed_start;
        let mut turn_end = target.turn_start;
        if entry.phase_synced {
            let last = target.last_frame as f64;
            target_frame = (self.frame + length as f64) % last; // fmod
            speed_end = (target.speed_end - target.speed_start) / last + target.speed_start;
            turn_end = (target.turn_end - target.turn_start) / last + target.turn_start;
        }
        self.blend_serial += 1;
        self.blend = Some(Blend {
            source: self.current.name.clone(),
            source_frame: self.frame as f32,
            target: target.name.clone(),
            target_frame: target_frame as f32,
            length,
            serial: self.blend_serial,
        });
        let blend = Motion {
            name: INTERPOLATION.to_owned(),
            speed_start: self.speed,
            speed_end,
            turn_start: self.turn,
            turn_end,
            max_turn: 2.0 * PI,
            rate: 1.0,
            sound_delay: 0.0,
            sound: None,
            texture_events: Vec::new(),
            next: target.name.clone(),
            next_start: target_frame,
            last_frame: length - 1,
            transitions: Vec::new(),
        };
        self.set(Rc::new(blend), 0.0);
    }

    /// Step (00409b60). Appends sounds and cycle ends in the order they happened.
    pub fn step(
        &mut self,
        scale: f64,
        desk_width: f64,
        desk_height: f64,
        sounds: &mut Vec<String>,
    ) -> Vec<CycleEnd> {
        let mut cycle_ends = Vec::new();
        for _ in 0..SUB_STEPS {
            let v = self.speed * self.base_speed * scale;
            self.x += self.heading.sin() * v * 2.5;
            self.y += self.heading.cos() * v * -1.5;
            self.x = swift_min(swift_max(self.x, scale * 10.0), desk_width - scale * 10.0);
            self.y = swift_min(swift_max(self.y, scale * 5.0), desk_height - scale * 5.0);

            let mut turn_by = self.turn;
            if self.steer != 0.0 {
                turn_by = self.steer + self.turn;
                if turn_by.abs() > self.current.max_turn {
                    turn_by = (if turn_by <= 0.0 { -1.0 } else { 1.0 }) * self.current.max_turn;
                }
            }
            self.heading += turn_by;
            self.speed += self.d_speed;
            self.turn += self.d_turn;
            self.frame += self.current.rate;

            if self.sound_countdown >= 0.0 {
                self.sound_countdown -= self.current.rate;
                if self.sound_countdown < 0.0 {
                    if let Some(sound) = &self.current.sound {
                        sounds.push(sound.clone());
                    }
                }
            }
            if self.texture_countdown >= 0.0 {
                self.texture_countdown -= self.current.rate;
                if self.texture_countdown < 0.0 {
                    self.set_texture(self.pending_texture);
                    self.texture_countdown = -1.0;
                    let frame = self.frame;
                    if let Some(&(at, texture)) =
                        self.current.texture_events.iter().find(|&&(at, _)| frame < at as f64)
                    {
                        self.texture_countdown = at as f64 - frame;
                        self.pending_texture = texture;
                    }
                }
            }
            if self.current.last_frame as f64 <= self.frame {
                cycle_ends.push(CycleEnd {
                    name: self.current.name.clone(),
                    loops_onto_itself: self.current.next == self.current.name,
                });
                if let Some(next) = crate::find(&self.motions, &self.current.next).cloned() {
                    let start = self.current.next_start;
                    self.set(next, start);
                }
            }
        }
        self.steer = 0.0;
        cycle_ends
    }
}

/// `Swift.max`/`Swift.min`: a desktop smaller than the margins must not panic like `clamp`.
fn swift_max(x: f64, y: f64) -> f64 {
    if y >= x {
        y
    } else {
        x
    }
}

fn swift_min(x: f64, y: f64) -> f64 {
    if y < x {
        y
    } else {
        x
    }
}
