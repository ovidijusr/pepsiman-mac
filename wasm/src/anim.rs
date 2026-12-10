//! `BACTree`, `SwingTwistMath`, `TRALoader`, `PepsiPoseSource`.
//!
//! The original runs x87 at 53-bit precision: every chain is evaluated in f64 and rounded
//! to f32 only where the game stores a float (specs/anim.md §7).

use crate::assets::{BacPart, MotionGraph, Reader, MAGIC};
use crate::Result;

/// Row-major 3x4 affine transform.
pub type PartTransform = [[f32; 4]; 3];

// MARK: - BACTree

/// Parent of the part(s) attached to the model's own root node.
pub const ROOT: i32 = -1;

/// Parent table rebuilt from the DFS pre-order flags. Iterative form of the Swift
/// recursion, so a malformed file cannot exhaust the Wasm stack.
pub fn parents(parts: &[BacPart]) -> Option<Vec<i32>> {
    let mut parents = Vec::with_capacity(parts.len());
    // Parent for each open level; the last entry is the level being filled.
    let mut levels: Vec<i32> = Vec::new();
    // The original starts with parent index 0, so a sibling of part 0 would hang off part 0.
    if !parts.is_empty() {
        levels.push(0);
    }
    // For each open level above the current one: does the part that opened it have a sibling?
    let mut resume: Vec<bool> = Vec::new();
    while let Some(&parent) = levels.last() {
        let i = parents.len();
        if i >= parts.len() {
            return None;
        }
        parents.push(if i == 0 { ROOT } else { parent });
        if parts[i].flag0 != 0 {
            resume.push(parts[i].flag1 != 0);
            levels.push(i as i32);
            continue;
        }
        let mut more = parts[i].flag1 != 0;
        while !more {
            levels.pop();
            match resume.pop() {
                Some(m) => more = m,
                None => break,
            }
        }
    }
    (parents.len() == parts.len()).then_some(parents)
}

// MARK: - SwingTwistMath

/// Row-major 3x3 acting on column vectors.
#[derive(Clone, Copy, PartialEq)]
pub struct Mat33(pub [[f32; 3]; 3]);

const IDENTITY: Mat33 = Mat33([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]]);

/// Row dot product, summed in the original's x, z, y order.
fn dot(a: [f32; 3], b: [f32; 3]) -> f64 {
    a[0] as f64 * b[0] as f64 + a[2] as f64 * b[2] as f64 + a[1] as f64 * b[1] as f64
}

impl Mat33 {
    fn mul(&self, b: &Mat33) -> Mat33 {
        let mut out = [[0f32; 3]; 3];
        for (row, x) in out.iter_mut().zip(&self.0) {
            for c in 0..3 {
                row[c] = (x[0] as f64 * b.0[0][c] as f64
                    + x[1] as f64 * b.0[1][c] as f64
                    + x[2] as f64 * b.0[2][c] as f64) as f32;
            }
        }
        Mat33(out)
    }

    fn transposed(&self) -> Mat33 {
        let m = &self.0;
        Mat33([[m[0][0], m[1][0], m[2][0]], [m[0][1], m[1][1], m[2][1]], [m[0][2], m[1][2], m[2][2]]])
    }

    /// `M * diag(s)`.
    fn scaling_columns(&self, s: [f32; 3]) -> Mat33 {
        let mut out = self.0;
        for row in &mut out {
            for c in 0..3 {
                row[c] *= s[c];
            }
        }
        Mat33(out)
    }
}

/// Affine transform `p' = r * p + t`.
#[derive(Clone, Copy)]
pub struct Mat34 {
    pub r: Mat33,
    pub t: [f32; 3],
}

impl Mat34 {
    /// `parent * local`, including the original's uneven rounding of x, y and z (§4.1).
    fn compose(p: &Mat34, l: &Mat34) -> Mat34 {
        let [r0, r1, r2] = p.r.0;
        let x = (dot(r0, l.t) + p.t[0] as f64) as f32;
        let y = ((dot(r1, l.t) as f32) as f64 + p.t[1] as f64) as f32;
        let z_dot = (r2[2] as f64 * l.t[2] as f64
            + l.t[1] as f64 * r2[1] as f64
            + r2[0] as f64 * l.t[0] as f64) as f32;
        let z = (z_dot as f64 + p.t[2] as f64) as f32;
        Mat34 { r: p.r.mul(&l.r), t: [x, y, z] }
    }

    fn part_transform(&self) -> PartTransform {
        let [r0, r1, r2] = self.r.0;
        [
            [r0[0], r0[1], r0[2], self.t[0]],
            [r1[0], r1[1], r1[2], self.t[1]],
            [r2[0], r2[1], r2[2], self.t[2]],
        ]
    }
}

/// Root heading: right-handed rotation about +Y.
fn rot_y(angle: f32) -> Mat33 {
    let s = (angle as f64).sin() as f32;
    let c = (angle as f64).cos() as f32;
    Mat33([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]])
}

/// The length stays at double precision until after the divide.
fn normalized(v: [f32; 3]) -> [f32; 3] {
    let length = dot(v, v).sqrt();
    [
        (v[0] as f64 / length) as f32,
        (v[1] as f64 / length) as f32,
        (v[2] as f64 / length) as f32,
    ]
}

/// `Swing((0,1,0) -> d) * RotY(twist)` for a unit vector `d`.
fn from_dir_twist(d: [f32; 3], twist: f32) -> Mat33 {
    let xx = (d[0] as f64 * d[0] as f64) as f32;
    let zz = (d[2] as f64 * d[2] as f64) as f32;
    let sf = (twist as f64).sin() as f32;
    let cf = (twist as f64).cos() as f32;
    let (s, c) = (sf as f64, cf as f64);
    let (x, y, z) = (d[0] as f64, d[1] as f64, d[2] as f64);

    // d is parallel to the Y axis: the swing axis is undefined.
    if xx == 0.0 && zz == 0.0 {
        return Mat33([[cf, 0.0, sf], [0.0, d[1], 0.0], [(-(s * y)) as f32, 0.0, (y * c) as f32]]);
    }
    let k = (1.0 - y) / (zz as f64 + xx as f64);
    // The original keeps `k` in a register but stores these three as floats.
    let xz = ((z * x * k) as f32) as f64;
    let a = ((xx as f64 * k + y) as f32) as f64;
    let b = ((k * zz as f64 + y) as f32) as f64;
    Mat33([
        [(b * c + s * xz) as f32, d[0], (s * b - xz * c) as f32],
        [(s * z - x * c) as f32, d[1], (-(z * c + s * x)) as f32],
        [(-(s * a + xz * c)) as f32, d[2], (a * c - s * xz) as f32],
    ])
}

/// Per-bone base matrix. Every shipped base angle is zero, which gives the identity.
fn from_angles(a: f32, b: f32, c: f32) -> Mat33 {
    let (sa, ca) = ((a as f64).sin(), (a as f64).cos());
    let (sb, cb) = ((b as f64).sin(), (b as f64).cos());
    let (sc, cc) = ((c as f64).sin(), (c as f64).cos());
    let f2 = cc * cc + sc * sc * ca;
    let f3 = (1.0 - ca) * sc * cc;
    let f4 = sc * sa;
    let r00 = (f3 * sb + f2 * cb) as f32;
    let r02 = (f3 * cb - f2 * sb) as f32;
    let r10 = (sa * cc * sb - f4 * cb) as f32;
    let r11 = ca as f32;
    let r12 = (sa * cc * cb + f4 * sb) as f32;
    let r01 = f4 as f32;
    let row2 = [
        (r01 as f64 * r12 as f64 - r02 as f64 * r11 as f64) as f32,
        (r02 as f64 * r10 as f64 - r12 as f64 * r00 as f64) as f32,
        (r11 as f64 * r00 as f64 - r01 as f64 * r10 as f64) as f32,
    ];
    Mat33([[r00, r01, r02], [r10, r11, r12], row2])
}

// MARK: - TRA

#[derive(Clone, Copy)]
struct Key {
    frame: i32,
    dt: f32,
    v: f32,
    dv: f32,
}

/// Linear sampling of one (never empty) channel. `ti` picks the segment, `t` gives the
/// fraction; past the last key the value is held (§3.1).
fn sample_curve(keys: &[Key], t: f32, ti: i32) -> f32 {
    let mut j = 1;
    while j < keys.len() && !(ti < keys[j].frame) {
        j += 1;
    }
    if j >= keys.len() {
        return keys[keys.len() - 1].v;
    }
    let k = keys[j - 1];
    ((t as f64 - k.frame as f64) / k.dt as f64 * k.dv as f64 + k.v as f64) as f32
}

/// Negative times clamp to zero.
fn clamped_time(t: f32) -> (f32, i32) {
    if t < 0.0 {
        (0.0, 0)
    } else {
        (t, t as i32)
    }
}

#[derive(Clone, Copy)]
struct BakedPose {
    frame: i32,
    next: i32,
    mat: Mat34,
}

#[derive(Clone)]
struct BoneTrack {
    /// No base matrices and no scaling.
    fast: bool,
    b: Mat33,
    ba: Mat33,
    at: Mat33,
    /// Tx, Ty, Tz, Sx, Sy, Sz, Dx, Dy, Dz, twist. The last four are stored negated.
    curves: [Vec<Key>; 10],
    /// Poses that hold over a whole key segment.
    baked: Vec<BakedPose>,
}

impl BoneTrack {
    /// The ten raw channel values, ignoring the baked cache.
    fn sample(&self, time: f32) -> [f32; 10] {
        let (t, ti) = clamped_time(time);
        core::array::from_fn(|c| sample_curve(&self.curves[c], t, ti))
    }

    fn local(&self, time: f32) -> Mat34 {
        let (t, ti) = clamped_time(time);
        for entry in &self.baked {
            if entry.frame <= ti && ti < entry.next {
                return entry.mat;
            }
        }

        let v = self.sample(t);
        let direction = normalized([v[6], v[7], v[8]]);
        let rotation = from_dir_twist(direction, v[9]);
        let translation = [v[0], v[1], v[2]];
        if self.fast {
            return Mat34 { r: rotation, t: translation };
        }

        let scaled = self.ba.mul(&rotation).mul(&self.at).scaling_columns([v[3], v[4], v[5]]);
        Mat34 {
            r: scaled,
            t: [
                dot(self.b.0[0], translation) as f32,
                dot(self.b.0[1], translation) as f32,
                dot(self.b.0[2], translation) as f32,
            ],
        }
    }

    /// BakeStatic (§2.6): a segment in which no channel moves by more than 0.01 is frozen
    /// at its first frame. This changes the output, so it is part of the format.
    fn bake_static(&mut self) {
        self.baked = Vec::new();
        let mut frames: Vec<i32> = self.curves.iter().flatten().map(|k| k.frame).collect();
        frames.sort_unstable();
        frames.dedup();
        let mut entries = Vec::new();
        for (index, &frame) in frames.iter().enumerate() {
            let flat = self.curves.iter().all(|keys| match keys.iter().position(|k| frame < k.frame) {
                Some(j) if j > 0 => (keys[j - 1].v as f64 - keys[j].v as f64).abs() <= 0.01,
                _ => true,
            });
            if !flat {
                continue;
            }
            let next = frames.get(index + 1).copied().unwrap_or(i32::MAX);
            entries.push(BakedPose { frame, next, mat: self.local(frame as f32) });
        }
        self.baked = entries;
    }
}

/// A loaded `.TRA` clip, or a two-key transition blend built from two clips.
pub struct Animation {
    /// The clip's last frame number; the header's frame count minus one.
    pub last_frame: i32,
    tracks: Vec<BoneTrack>,
}

impl Animation {
    pub fn frame_count(&self) -> i32 {
        self.last_frame + 1
    }

    pub fn bone_count(&self) -> usize {
        self.tracks.len()
    }
}

pub fn parse_tra(data: &[u8]) -> Result<Animation> {
    fn finite(r: &mut Reader) -> Result<f32> {
        let value = r.f32()?;
        if value.is_finite() {
            Ok(value)
        } else {
            Err("tra: non-finite value")
        }
    }

    let mut r = Reader::new(data);
    if r.u32()? != MAGIC {
        return Err("tra: bad magic");
    }
    let frame_count = r.i16()?;
    let bone_count = r.i16()?;
    if frame_count <= 0 || bone_count <= 0 {
        return Err("tra: bad frame or bone count");
    }

    let mut tracks = Vec::new();
    for _ in 0..bone_count {
        let mut base = [0f32; 6];
        for value in &mut base {
            *value = finite(&mut r)?;
        }
        let a = from_angles(base[0], base[1], base[2]);
        let b = from_angles(base[3], base[4], base[5]);
        let mut fast = a == IDENTITY && b == IDENTITY;

        let mut curves: [Vec<Key>; 10] = Default::default();
        for (channel, curve) in curves.iter_mut().enumerate() {
            let count = r.i16()?;
            // The original dereferences NULL on an empty channel.
            if count <= 0 {
                return Err("tra: channel without keys");
            }
            let mut raw: Vec<(i32, f32)> = Vec::new();
            for _ in 0..count {
                let frame = r.i16()? as i32;
                match raw.last() {
                    Some(&(previous, _)) if frame <= previous => {
                        return Err("tra: key frames must increase")
                    }
                    None if frame != 0 => return Err("tra: first key must be frame 0"),
                    _ => {}
                }
                raw.push((frame, finite(&mut r)?));
            }
            if (3..=5).contains(&channel) && raw.iter().any(|&(_, v)| v != 1.0) {
                fast = false;
            }

            let signed = |v: f32| if channel >= 6 { -v } else { v };
            *curve = (0..raw.len())
                .map(|i| {
                    let (frame, v) = raw[i];
                    let v = signed(v);
                    match raw.get(i + 1) {
                        Some(&(next_frame, next)) => Key {
                            frame,
                            dt: (next_frame - frame) as f32,
                            v,
                            dv: signed(next) - v,
                        },
                        None => Key { frame, dt: 0.0, v, dv: 0.0 },
                    }
                })
                .collect();
        }

        let mut track =
            BoneTrack { fast, b, ba: b.mul(&a), at: a.transposed(), curves, baked: Vec::new() };
        track.bake_static();
        tracks.push(track);
    }
    if r.offset != data.len() {
        return Err("tra: trailing bytes");
    }
    Ok(Animation { last_frame: frame_count as i32 - 1, tracks })
}

// MARK: - PepsiPoseSource

/// Evaluates the skeleton from the `.TRA` clips. Queries about an unknown state return an
/// empty vector.
pub struct PoseSource {
    pub parents: Vec<i32>,
    clips: Vec<(String, Animation)>,
}

impl PoseSource {
    pub fn new(
        parts: &[BacPart],
        animations: Vec<(String, Animation)>,
        motion: &MotionGraph,
    ) -> Result<PoseSource> {
        let parents = parents(parts).ok_or("pose: bad hierarchy")?;
        for (name, animation) in &animations {
            if animation.bone_count() != parents.len() {
                return Err("pose: bone count differs from model");
            }
            let state = crate::find(&motion.states, name).ok_or("pose: clip not in motion graph")?;
            // Header lines: speed, turn, rate, ..., next clip.
            let header = &state.raw_header;
            if header.len() <= 3 || !header[2].parse::<f64>().is_ok_and(|rate| rate > 0.0) {
                return Err("pose: header has no usable rate and successor");
            }
        }
        Ok(PoseSource { parents, clips: animations })
    }

    pub fn animation(&self, state: &str) -> Option<&Animation> {
        crate::find(&self.clips, state)
    }

    pub fn frame_count(&self, state: &str) -> Option<i32> {
        self.animation(state).map(Animation::frame_count)
    }

    /// Model space: the heading is excluded. This is what the renderer consumes.
    pub fn model_pose(&self, state: &str, frame: f32) -> Vec<PartTransform> {
        self.animation(state).map(|a| self.composed(a, frame, None)).unwrap_or_default()
    }

    pub fn model_pose_of(&self, animation: &Animation, frame: f32) -> Vec<PartTransform> {
        self.composed(animation, frame, None)
    }

    /// World space: the hierarchy composed under a root rotated by the heading.
    pub fn world_pose_of(&self, animation: &Animation, frame: f32, yaw: f32) -> Vec<PartTransform> {
        self.composed(animation, frame, Some(Mat34 { r: rot_y(yaw), t: [0.0; 3] }))
    }

    /// Each part relative to its parent.
    pub fn local_pose_of(&self, animation: &Animation, frame: f32) -> Vec<PartTransform> {
        animation.tracks.iter().map(|t| t.local(frame).part_transform()).collect()
    }

    fn composed(&self, animation: &Animation, frame: f32, root: Option<Mat34>) -> Vec<PartTransform> {
        let mut out: Vec<Mat34> = Vec::with_capacity(self.parents.len());
        for (index, &parent) in self.parents.iter().enumerate() {
            let local = animation.tracks[index].local(frame);
            let above = if parent == ROOT { root } else { Some(out[parent as usize]) };
            out.push(match above {
                Some(above) => Mat34::compose(&above, &local),
                None => local,
            });
        }
        out.iter().map(Mat34::part_transform).collect()
    }

    /// The transition clip from `from` at `from_frame` to `to` at `to_frame`: a linear
    /// blend of every channel (not a slerp), §6.2. `length` is the original's `3 * n`.
    pub fn blend(
        &self,
        from: &str,
        from_frame: f32,
        to: &str,
        to_frame: f32,
        length: i32,
    ) -> Option<Animation> {
        let source = self.animation(from)?;
        let target = self.animation(to)?;
        if length < 2 || source.bone_count() != target.bone_count() {
            return None;
        }
        let last = length - 1;
        let tracks = source
            .tracks
            .iter()
            .zip(&target.tracks)
            .map(|(src, dst)| {
                let mut s = src.sample(from_frame);
                let mut d = dst.sample(to_frame);
                for v in [&mut s, &mut d] {
                    let n = normalized([v[6], v[7], v[8]]);
                    v[6..9].copy_from_slice(&n);
                }
                // The base matrices and the fast flag come from the source only.
                let mut track = BoneTrack {
                    fast: src.fast,
                    b: src.b,
                    ba: src.ba,
                    at: src.at,
                    curves: core::array::from_fn(|c| {
                        vec![
                            Key { frame: 0, dt: last as f32, v: s[c], dv: d[c] - s[c] },
                            Key { frame: last, dt: 0.0, v: d[c], dv: 0.0 },
                        ]
                    }),
                    baked: Vec::new(),
                };
                // A bone that does not move is evaluated once.
                if s == d {
                    let mat = track.local(0.0);
                    track.baked = vec![BakedPose { frame: 0, next: i32::MAX, mat }];
                }
                track
            })
            .collect();
        Some(Animation { last_frame: last, tracks })
    }
}
