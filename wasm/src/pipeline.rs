//! `MascotPipeline`: one original tick, Behavior → pose → software rasteriser.

use crate::anim::{Animation, PartTransform, PoseSource};
use crate::assets::{Atlas, BacPart, Config, MotionGraph};
use crate::behavior::{changes, Engine, Input};
use crate::motion::INTERPOLATION;
use crate::render::{Rasterizer, SizeStep, Sprite};
use crate::Result;

/// Everything the pipeline needs, already parsed.
pub struct Assets {
    pub parts: Vec<BacPart>,
    pub atlas: Atlas,
    pub config: Config,
    pub motion: MotionGraph,
    /// Keyed by the lowercased file stem, which matches the state names.
    pub animations: Vec<(String, Animation)>,
}

pub struct PipelineTick {
    pub changes: u8,
    pub sounds: Vec<String>,
    /// The sprite was re-rendered this tick.
    pub rendered: bool,
    /// The sprite's top-left moved (or it was re-rendered, which may move it too).
    pub moved: bool,
}

pub struct Pipeline {
    pub parts: Vec<BacPart>,
    pub poses: PoseSource,
    pub engine: Engine,
    pub rasterizer: Rasterizer,
    /// The last rendered sprite.
    pub sprite: Sprite,
    /// Desktop top-left of `sprite`.
    pub origin: (i64, i64),
    /// The texture the last render sampled: `Some(true)` is the alternate expression.
    pub rendered_alternate: Option<bool>,
    y_offset: f32,
    blend_cache: Option<(u64, Animation)>,
}

impl Pipeline {
    pub fn new(assets: Assets, size_step: i32, seed: u32) -> Result<Pipeline> {
        let Assets { parts, atlas, config, motion, animations } = assets;
        let uv_fits = parts.iter().flat_map(|p| &p.faces).all(|face| {
            face.corners[..face.count]
                .iter()
                .all(|c| c.u as usize <= atlas.base.width && c.v as usize <= atlas.base.height)
        });
        if !uv_fits {
            return Err("bac: UV outside the texture atlas");
        }
        let poses = PoseSource::new(&parts, animations, &motion)?;
        let engine = Engine::new(
            &motion,
            |name| poses.frame_count(name),
            config.base_speed,
            size_step,
            seed,
        )?;
        let rasterizer = Rasterizer::new(&parts, &atlas);
        Ok(Pipeline {
            parts,
            poses,
            engine,
            rasterizer,
            sprite: Sprite::default(),
            origin: (0, 0),
            rendered_alternate: None,
            y_offset: config.y_offset as f32,
            blend_cache: None,
        })
    }

    pub fn step(&mut self, input: &Input) -> PipelineTick {
        // The original remaps the texture at the start of a tick, so a swap made during
        // this tick's step is first sampled next tick (specs/render.md §2).
        let sampled = self.engine.motion.texture_index == 1;
        let tick = self.engine.step(input);

        let size_step = self.engine.size_step;
        let yaw = self.engine.motion.heading as f32;

        // A pure translation leaves the pixels alone; so does a texture change, until next tick.
        let needs_render = self.rendered_alternate != Some(sampled)
            || tick.changes & (changes::POSE | changes::SIZE) != 0;
        if needs_render {
            let transforms = self.current_pose();
            self.rasterizer.render_cropped(
                &self.parts,
                &transforms,
                size_step,
                yaw,
                sampled,
                &mut self.sprite,
            );
            self.rendered_alternate = Some(sampled);
        }
        let previous = self.origin;
        let offset_y = (self.y_offset as f64 * SizeStep::new(size_step).scale) as i64;
        self.origin = (
            (self.engine.motion.x as i64).saturating_add(self.sprite.bounds.min_x as i64),
            (self.engine.motion.y as i64)
                .saturating_add(offset_y + self.sprite.bounds.min_y as i64),
        );
        PipelineTick {
            changes: tick.changes,
            sounds: tick.sounds,
            rendered: needs_render,
            moved: needs_render || self.origin != previous,
        }
    }

    /// Model-space pose for the engine's current motion and frame. The heading goes to the
    /// rasteriser's yaw only, never into these matrices.
    pub fn current_pose(&mut self) -> Vec<PartTransform> {
        let motion = &self.engine.motion;
        let frame = motion.frame as f32;
        let blend = match &motion.blend {
            Some(blend) if motion.name() == INTERPOLATION => blend,
            _ => {
                self.blend_cache = None;
                return self.poses.model_pose(motion.name(), frame);
            }
        };
        if self.blend_cache.as_ref().map(|c| c.0) != Some(blend.serial) {
            let Some(animation) = self.poses.blend(
                &blend.source,
                blend.source_frame,
                &blend.target,
                blend.target_frame,
                blend.length,
            ) else {
                return self.poses.model_pose(&blend.target, 0.0);
            };
            self.blend_cache = Some((blend.serial, animation));
        }
        match &self.blend_cache {
            Some((_, animation)) => self.poses.model_pose_of(animation, frame),
            None => Vec::new(),
        }
    }
}
