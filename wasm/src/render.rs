//! `SoftwareRasterizer`: the original painter-sorted, affine, 8-bit rasteriser.

use crate::anim::PartTransform;
use crate::assets::{Atlas, BacPart};

pub const SCALES: [f64; 5] = [1.4, 1.8, 2.0, 2.2, 2.5];

const BUCKETS: usize = 5000;
const Z_MIN: f32 = 1000.0;
const Z_MAX: f32 = 6000.0;
const NONE: i32 = -1;

/// Projection and surface parameters for one of the five size steps.
#[derive(Clone, Copy)]
pub struct SizeStep {
    pub scale: f64,
    /// Sprite surface limits; a larger sprite is cropped at the right and bottom.
    pub surface_width: i32,
    pub surface_height: i32,
    pub focal: f32,
}

impl SizeStep {
    /// `step` is 1...5; out-of-range values are clamped.
    pub fn new(step: i32) -> SizeStep {
        let scale = SCALES[(step.clamp(1, 5) - 1) as usize];
        let width = (scale * 700.0) as i32 as f32;
        let fov: f32 = 1.7453293; // 100 degrees
        SizeStep {
            scale,
            surface_width: ((scale * 320.0) as i32 + 3) & !3,
            surface_height: (scale * 200.0) as i32,
            focal: (width as f64 * 0.5 / (fov as f64 * 0.5).tan()) as f32,
        }
    }
}

/// Bounds of the inserted vertices relative to the camera axis, y down; max is exclusive.
#[derive(Clone, Copy, Default)]
pub struct Bounds {
    pub min_x: i32,
    pub min_y: i32,
    pub max_x: i32,
    pub max_y: i32,
}

/// A tight-cropped indexed sprite. Index 0 is transparent.
#[derive(Default)]
pub struct Sprite {
    pub width: usize,
    pub height: usize,
    pub indices: Vec<u8>,
    pub bounds: Bounds,
}

struct Face {
    quad: bool,
    /// Global vertex indices and UVs; quads are stored as (a, b, d, c).
    v: [u32; 4],
    u: [i32; 4],
    t: [i32; 4],
    double_sided: bool,
    keyed: bool,
}

#[derive(Clone, Copy, Default)]
struct ScreenVertex {
    x: i32,
    y: i32,
    z: f32,
}

#[derive(Clone, Copy)]
struct Corner {
    x: i32,
    y: i32,
    u: i32,
    v: i32,
}

pub struct Rasterizer {
    faces: Vec<Face>,
    part_face_end: Vec<usize>,
    projected: Vec<ScreenVertex>,
    /// Painter buckets: intrusive lists of face indices.
    bucket_head: Vec<i32>,
    next_face: Vec<i32>,
    /// LUT-remapped copy of the atlas with a 2-pixel zero border.
    texels: Vec<u8>,
    texture_pitch: usize,
    /// `(texel offset, primary texel, alternate texel)`.
    swaps: Vec<(u32, u8, u8)>,
    alternate_applied: bool,
    /// Colours the output indices refer to: BMP colour `i` is at `i + 1`.
    pub palette: [[u8; 3]; 256],
    /// Scratch surface, sized for the largest step.
    surface: Vec<u8>,
}

fn remap(source: u8) -> u8 {
    if source == 0 {
        0
    } else {
        (source as u32 + 1).min(254) as u8
    }
}

impl Rasterizer {
    pub fn new(parts: &[BacPart], atlas: &Atlas) -> Rasterizer {
        let mut faces = Vec::new();
        let mut part_face_end = Vec::new();
        let mut base = 0u32;
        for part in parts {
            for face in &part.faces {
                let c = &face.corners;
                let quad = face.count == 4;
                // `c[2]` as the fourth corner is unused for triangles.
                let order = [c[0], c[1], if quad { c[3] } else { c[2] }, c[2]];
                let flags = !(face.material as i16 as i32);
                faces.push(Face {
                    quad,
                    v: order.map(|k| base + k.vertex_index as u32),
                    u: order.map(|k| k.u as i16 as i32),
                    t: order.map(|k| k.v as i16 as i32),
                    double_sided: flags & 1 != 0,
                    keyed: flags & 2 != 0,
                });
            }
            part_face_end.push(faces.len());
            base += part.vertices.len() as u32;
        }

        let bmp = &atlas.base;
        // Source pitch is the width rounded up to 4; the border adds 4 more (§6.2).
        let texture_pitch = ((bmp.width + 3) & !3) + 4;
        let mut texels = vec![0u8; texture_pitch * (bmp.height + 4)];
        for y in 0..bmp.height {
            for x in 0..bmp.width {
                texels[(y + 2) * texture_pitch + x + 2] = remap(bmp.pixels[y * bmp.width + x]);
            }
        }
        let swaps = atlas
            .alternate
            .iter()
            .map(|&(offset, alternate)| {
                let (x, y) = (offset as usize % bmp.width, offset as usize / bmp.width);
                let texel = (y + 2) * texture_pitch + x + 2;
                (texel as u32, remap(bmp.pixels[offset as usize]), remap(alternate))
            })
            .collect();

        let mut palette = [[0u8; 3]; 256];
        palette[1..255].copy_from_slice(&bmp.palette[..254]);
        palette[255] = [255; 3];

        let largest = SizeStep::new(5);
        Rasterizer {
            projected: vec![ScreenVertex::default(); base as usize],
            next_face: vec![NONE; faces.len()],
            bucket_head: vec![NONE; BUCKETS],
            faces,
            part_face_end,
            texels,
            texture_pitch,
            swaps,
            alternate_applied: false,
            palette,
            surface: vec![0; (largest.surface_width * largest.surface_height) as usize],
        }
    }

    /// Renders the sprite cropped to its projected bounds. `yaw` is applied as a further
    /// rotation about world Y on top of the model-space `transforms`.
    pub fn render_cropped(
        &mut self,
        parts: &[BacPart],
        transforms: &[PartTransform],
        size_step: i32,
        yaw: f32,
        alternate: bool,
        sprite: &mut Sprite,
    ) {
        self.select_texture(alternate);
        let step = SizeStep::new(size_step);
        let bounds = self.build_buckets(parts, transforms, step.focal, yaw);
        let pitch = step.surface_width;
        let width = (bounds.max_x - bounds.min_x).min(pitch) as usize;
        let height = (bounds.max_y - bounds.min_y).min(step.surface_height) as usize;
        let pitch = pitch as usize;

        sprite.width = width;
        sprite.height = height;
        sprite.bounds = bounds;
        sprite.indices.resize(width * height, 0);

        self.surface[..height * pitch].fill(0);
        let mut target = Target {
            pixels: &mut self.surface,
            pitch,
            x0: bounds.min_x,
            x1: bounds.min_x + step.surface_width,
            y0: bounds.min_y,
            y1: bounds.min_y + step.surface_height,
            texels: &self.texels,
            texture_pitch: self.texture_pitch as i32,
        };

        // Far to near; within a bucket, the last face inserted is drawn first.
        for &head in self.bucket_head.iter().rev() {
            let mut next = head;
            while next >= 0 {
                let face = &self.faces[next as usize];
                next = self.next_face[next as usize];
                let corner = |i: usize| {
                    let p = self.projected[face.v[i] as usize];
                    Corner { x: p.x, y: p.y, u: face.u[i], v: face.t[i] }
                };
                let (p1, p2) = (corner(1), corner(2));
                target.triangle(corner(0), p1, p2, face.keyed);
                if face.quad {
                    target.triangle(p1, p2, corner(3), face.keyed);
                }
            }
        }

        if width > 0 {
            for (row, out) in sprite.indices.chunks_exact_mut(width).enumerate() {
                out.copy_from_slice(&self.surface[row * pitch..][..width]);
            }
        }
    }

    fn select_texture(&mut self, alternate: bool) {
        if self.alternate_applied == alternate {
            return;
        }
        self.alternate_applied = alternate;
        for &(offset, primary, other) in &self.swaps {
            self.texels[offset as usize] = if alternate { other } else { primary };
        }
    }

    /// Projects every part, culls, and files each surviving face under its depth bucket.
    fn build_buckets(
        &mut self,
        parts: &[BacPart],
        transforms: &[PartTransform],
        focal: f32,
        yaw: f32,
    ) -> Bounds {
        self.bucket_head.fill(NONE);

        let cosine = (yaw as f64).cos() as f32;
        let sine = (yaw as f64).sin() as f32;

        let (mut min_x, mut min_y) = (0x7fffi32, 0x7fffi32);
        let (mut max_x, mut max_y) = (-0x8000i32, -0x8000i32);
        let mut vertex_base = 0;
        let mut face_start = 0;

        for ((part, transform), &face_end) in parts.iter().zip(transforms).zip(&self.part_face_end) {
            let m = view_transform(transform, cosine, sine);
            for (out, &v) in self.projected[vertex_base..].iter_mut().zip(&part.vertices) {
                *out = project(v, &m, focal);
            }
            vertex_base += part.vertices.len();

            for face_index in face_start..face_end {
                let face = &self.faces[face_index];
                let at = |i: usize| self.projected[face.v[i] as usize];
                let (a, b, c) = (at(0), at(1), at(2));
                if !face.double_sided {
                    let cross = a
                        .y
                        .wrapping_sub(b.y)
                        .wrapping_mul(c.x.wrapping_sub(b.x))
                        .wrapping_add(c.y.wrapping_sub(b.y).wrapping_mul(b.x.wrapping_sub(a.x)));
                    if cross <= 0 {
                        continue;
                    }
                }
                // `d` repeats `a` for triangles, so it never widens the bounds.
                let d = if face.quad { at(3) } else { a };
                let near = a.z.min(b.z).min(c.z.min(d.z));
                let far = a.z.max(b.z).max(c.z.max(d.z));
                let key = ((near as f64 + far as f64) * 0.5) as f32;
                if !(key >= Z_MIN && key < Z_MAX) {
                    continue;
                }

                min_x = min_x.min(a.x).min(b.x).min(c.x).min(d.x);
                min_y = min_y.min(a.y).min(b.y).min(c.y).min(d.y);
                max_x = max_x.max(a.x).max(b.x).max(c.x).max(d.x);
                max_y = max_y.max(a.y).max(b.y).max(c.y).max(d.y);

                let bucket = (key - Z_MIN) as usize;
                self.next_face[face_index] = self.bucket_head[bucket];
                self.bucket_head[bucket] = face_index as i32;
            }
            face_start = face_end;
        }

        if max_x == -0x8000 {
            return Bounds { min_x: -100, min_y: -100, max_x: -99, max_y: -99 };
        }
        Bounds { min_x, min_y, max_x, max_y }
    }
}

/// `VM · PM`, where `VM = V · RotY(yaw)` and `V` maps `(X, Y, Z)` to `(-X, Y - 600, 3000 - Z)`.
fn view_transform(p: &PartTransform, cosine: f32, sine: f32) -> PartTransform {
    let (c, s) = (cosine as f64, sine as f64);
    let x = |i: usize| (-c * p[0][i] as f64 - s * p[2][i] as f64) as f32;
    let z = |i: usize| (s * p[0][i] as f64 - c * p[2][i] as f64) as f32;
    [
        [x(0), x(1), x(2), x(3)],
        [p[1][0], p[1][1], p[1][2], (p[1][3] as f64 - 600.0) as f32],
        [z(0), z(1), z(2), (s * p[0][3] as f64 - c * p[2][3] as f64 + 3000.0) as f32],
    ]
}

/// Keeps the original's summation order and float/double rounding points (§3.3).
fn project(v: [f32; 3], m: &PartTransform, focal: f32) -> ScreenVertex {
    let (x, y, z) = (v[0] as f64, v[1] as f64, v[2] as f64);
    let m = |r: usize, c: usize| m[r][c] as f64;
    let view_x = (((m(0, 1) * y + m(0, 2) * z) + m(0, 0) * x) + m(0, 3)) as f32;
    let view_y = (((m(1, 2) * z + m(1, 0) * x) + m(1, 1) * y) + m(1, 3)) as f32;
    let view_z = (((m(2, 0) * x + m(2, 1) * y) + m(2, 2) * z) + m(2, 3)) as f32;
    let s = focal / view_z;
    ScreenVertex {
        x: truncate(s as f64 * view_x as f64),
        y: 0i32.wrapping_sub(truncate(s as f64 * view_y as f64)),
        z: view_z,
    }
}

/// Truncation toward zero; degenerate input maps to 0.
fn truncate(value: f64) -> i32 {
    if value.abs() < 1_000_000.0 {
        value as i32
    } else {
        0
    }
}

struct Target<'a> {
    pixels: &'a mut [u8],
    pitch: usize,
    x0: i32,
    x1: i32,
    y0: i32,
    y1: i32,
    texels: &'a [u8],
    texture_pitch: i32,
}

#[inline(always)]
fn fixed(v: i32) -> i32 {
    v.wrapping_shl(16)
}

#[inline(always)]
fn delta(a: i32, b: i32) -> i32 {
    fixed(a.wrapping_sub(b))
}

/// The two walking edges of a trapezoid plus the texture coordinate on the left one.
struct Edges {
    y: i32,
    xl: i32,
    ul: i32,
    vl: i32,
}

impl Target<'_> {
    /// 16.16 fixed-point affine triangle (§5). All arithmetic wraps like the original's Int32.
    fn triangle(&mut self, p0: Corner, p1: Corner, p2: Corner, keyed: bool) {
        let outcode = |q: &Corner| {
            (if q.x < self.x0 { 1 } else if q.x >= self.x1 { 2 } else { 0 })
                | (if q.y < self.y0 { 4 } else if q.y >= self.y1 { 8 } else { 0 })
        };
        if outcode(&p0) & outcode(&p1) & outcode(&p2) != 0 {
            return;
        }

        // Sort by y with the original's exact tie rules.
        let (top, mid, bot) = if !(p1.y < p0.y || p2.y < p0.y) {
            if p2.y < p1.y {
                (p0, p2, p1)
            } else {
                (p0, p1, p2)
            }
        } else if p2.y < p1.y {
            if p0.y <= p1.y {
                (p2, p0, p1)
            } else {
                (p2, p1, p0)
            }
        } else if p0.y <= p2.y {
            (p1, p0, p2)
        } else {
            (p1, p2, p0)
        };

        let mut e = Edges {
            y: top.y,
            xl: fixed(top.x).wrapping_add(0x8000),
            ul: fixed(top.u).wrapping_add(0x8000),
            vl: fixed(top.v).wrapping_add(0x8000),
        };
        if bot.y == e.y {
            return;
        }

        let height = bot.y.wrapping_sub(e.y);
        let dxl = delta(bot.x, top.x).wrapping_div(height);
        let dul = delta(bot.u, top.u).wrapping_div(height);
        let dvl = delta(bot.v, top.v).wrapping_div(height);

        // Horizontal gradients, measured once at the middle row.
        let upper = mid.y.wrapping_sub(e.y);
        let ex = delta(mid.x, top.x);
        let eu = delta(mid.u, top.u);
        let ev = delta(mid.v, top.v);
        let mut width = ex.wrapping_sub(dxl.wrapping_mul(upper)).wrapping_add(0x8000) >> 16;
        if width == 0 {
            return;
        }
        if width < 0 {
            width = 0i32.wrapping_sub(width);
        }
        if width < 5 {
            width = 4;
        }
        let dudx = eu.wrapping_sub(dul.wrapping_mul(upper)).wrapping_div(width);
        let dvdx = ev.wrapping_sub(dvl.wrapping_mul(upper)).wrapping_div(width);
        let step_l = (dxl, dul, dvl);

        if upper > 0 {
            let dxs = ex.wrapping_div(upper);
            let end = e.y.wrapping_add(upper);
            if dxl < dxs {
                let mut xs = e.xl;
                self.long_left(&mut e, end, &mut xs, step_l, dxs, (dudx, dvdx), keyed);
            } else {
                // Long edge on the right. ul/vl are deliberately not advanced here.
                let short = (e.xl, e.ul, e.vl);
                let step_s = (dxs, eu.wrapping_div(upper), ev.wrapping_div(upper));
                self.long_right(&mut e, end, short, step_s, dxl, (dudx, dvdx), keyed);
            }
        }

        let lower = bot.y.wrapping_sub(mid.y);
        if lower == 0 {
            return;
        }
        let dxs = delta(bot.x, mid.x).wrapping_div(lower);
        let mut xs = fixed(mid.x).wrapping_add(0x8000);
        if dxs < dxl {
            self.long_left(&mut e, bot.y, &mut xs, step_l, dxs, (dudx, dvdx), keyed);
        } else {
            let step_s = (
                dxs,
                delta(bot.u, mid.u).wrapping_div(lower),
                delta(bot.v, mid.v).wrapping_div(lower),
            );
            let short = (
                xs,
                fixed(mid.u).wrapping_add(0x8000),
                fixed(mid.v).wrapping_add(0x8000),
            );
            self.long_right(&mut e, bot.y, short, step_s, dxl, (dudx, dvdx), keyed);
        }
    }

    /// Rows up to `end` with the long edge on the left, which carries the texture.
    #[allow(clippy::too_many_arguments)]
    fn long_left(
        &mut self,
        e: &mut Edges,
        end: i32,
        xs: &mut i32,
        (dxl, dul, dvl): (i32, i32, i32),
        dxs: i32,
        (dudx, dvdx): (i32, i32),
        keyed: bool,
    ) {
        while e.y < end {
            self.span(e.y, e.xl >> 16, *xs >> 16, e.ul, e.vl, dudx, dvdx, keyed);
            e.y = e.y.wrapping_add(1);
            e.xl = e.xl.wrapping_add(dxl);
            *xs = xs.wrapping_add(dxs);
            e.ul = e.ul.wrapping_add(dul);
            e.vl = e.vl.wrapping_add(dvl);
        }
    }

    /// Rows up to `end` with the short edge on the left, walking spans right to left.
    #[allow(clippy::too_many_arguments)]
    fn long_right(
        &mut self,
        e: &mut Edges,
        end: i32,
        (mut xs, mut us, mut vs): (i32, i32, i32),
        (dxs, dus, dvs): (i32, i32, i32),
        dxl: i32,
        (dudx, dvdx): (i32, i32),
        keyed: bool,
    ) {
        while e.y < end {
            self.span(
                e.y,
                xs >> 16,
                e.xl >> 16,
                us,
                vs,
                0i32.wrapping_sub(dudx),
                0i32.wrapping_sub(dvdx),
                keyed,
            );
            e.y = e.y.wrapping_add(1);
            e.xl = e.xl.wrapping_add(dxl);
            xs = xs.wrapping_add(dxs);
            us = us.wrapping_add(dus);
            vs = vs.wrapping_add(dvs);
        }
    }

    /// One row, `[from, to)`. `du`/`dv` already carry the walking direction's sign.
    #[allow(clippy::too_many_arguments)]
    #[inline(always)]
    fn span(&mut self, y: i32, from: i32, to: i32, u0: i32, v0: i32, du: i32, dv: i32, keyed: bool) {
        if y < self.y0 || y >= self.y1 {
            return;
        }
        let (mut x, mut u, mut v) = (from, u0, v0);
        if x < self.x0 {
            let skipped = self.x0.wrapping_sub(x);
            u = u.wrapping_add(du.wrapping_mul(skipped));
            v = v.wrapping_add(dv.wrapping_mul(skipped));
            x = self.x0;
        }
        let end = to.min(self.x1);
        if x >= end {
            return;
        }
        let start = (y - self.y0) as usize * self.pitch + (x - self.x0) as usize;
        for out in &mut self.pixels[start..start + (end - x) as usize] {
            // A negative offset casts to a huge usize and reads as transparent.
            let offset = (v >> 16).wrapping_mul(self.texture_pitch).wrapping_add(u >> 16);
            let texel = self.texels.get(offset as usize).copied().unwrap_or(0);
            if !keyed || texel != 0 {
                *out = texel;
            }
            u = u.wrapping_add(du);
            v = v.wrapping_add(dv);
        }
    }
}
