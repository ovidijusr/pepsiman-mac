//! The Rust core against the dumps of the original 1998 binary, from the initial state
//! alone: 1024x768, cursor pinned at (0, 0), active mode, +40 ms per tick, rand seed 1.

use std::fs;
use std::path::{Path, PathBuf};

use pepsi_wasm::anim::{parse_tra, PartTransform};
use pepsi_wasm::assets::{parse_bac, parse_bmp, parse_mot, parse_tbd, Atlas};
use pepsi_wasm::behavior::Input;
use pepsi_wasm::host::{Host, MOVED, RENDERED, SIZE_CHANGED, SOUND_READY};
use pepsi_wasm::motion::INTERPOLATION;
use pepsi_wasm::pipeline::{Assets, Pipeline};

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap().to_owned()
}

fn read(path: &str) -> Vec<u8> {
    fs::read(root().join(path)).unwrap_or_else(|e| panic!("{path}: {e}"))
}

fn resource(name: &str) -> Vec<u8> {
    read(&format!("assets/blue pepsi/{name}"))
}

fn clips() -> Vec<(String, Vec<u8>)> {
    let mut clips: Vec<_> = fs::read_dir(root().join("assets/blue pepsi"))
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("tra")))
        .map(|p| {
            let name = p.file_stem().unwrap().to_str().unwrap().to_lowercase();
            (name, fs::read(p).unwrap())
        })
        .collect();
    clips.sort();
    clips
}

fn host(size_step: i32) -> Host {
    let mut host = Host::default();
    host.load_bac(&resource("pepsiman.bac")).unwrap();
    host.load_bmp(0, &resource("pepsi(blue).bmp")).unwrap();
    host.load_bmp(1, &resource("pepsi(blue)2.bmp")).unwrap();
    host.load_tbd(&read("assets/blue pepsi.tbd")).unwrap();
    host.load_mot(&resource("figure.mot")).unwrap();
    for (name, data) in clips() {
        host.load_tra(name.as_bytes(), &data).unwrap();
    }
    host.init_engine(size_step, 1, 1024, 768).unwrap();
    host
}

// MARK: - Minimal readers for the oracle's files

struct Frame {
    tick: u64,
    file: String,
    texture: i32,
    bounds: [i32; 4],
    screen: [i32; 2],
}

/// The value after `"key": ` in one flat JSON line.
fn field<'a>(line: &'a str, key: &str) -> &'a str {
    let marker = format!("\"{key}\": ");
    let rest = &line[line.find(&marker).unwrap_or_else(|| panic!("no {key}")) + marker.len()..];
    match rest.as_bytes()[0] {
        b'[' => &rest[1..rest.find(']').unwrap()],
        b'"' => &rest[1..][..rest[1..].find('"').unwrap()],
        _ => &rest[..rest.find([',', '}']).unwrap()],
    }
}

fn numbers<const N: usize>(list: &str) -> [i32; N] {
    let mut it = list.split(", ").map(|n| n.parse().unwrap());
    core::array::from_fn(|_| it.next().unwrap())
}

fn frames() -> Vec<Frame> {
    String::from_utf8(read("oracle/logs/frames.jsonl"))
        .unwrap()
        .lines()
        .map(|l| Frame {
            tick: field(l, "tick").parse().unwrap(),
            file: field(l, "file").to_owned(),
            texture: field(l, "texture").parse().unwrap(),
            bounds: numbers(field(l, "bounds")),
            screen: numbers(field(l, "screen")),
        })
        .collect()
}

fn golden(file: &str) -> (i32, i32, Vec<u8>) {
    let path = root().join(format!("oracle/goldens/{file}.png"));
    let mut reader = png::Decoder::new(fs::File::open(path).unwrap()).read_info().unwrap();
    let mut data = vec![0; reader.output_buffer_size()];
    let info = reader.next_frame(&mut data).unwrap();
    assert_eq!(info.color_type, png::ColorType::Rgba);
    assert_eq!(info.bit_depth, png::BitDepth::Eight);
    data.truncate(info.buffer_size());
    (info.width as i32, info.height as i32, data)
}

fn set_input(host: &mut Host, tick: u64, cursor: (f64, f64)) {
    let none = (f64::NAN, f64::NAN);
    host.set_input(100_000 + (tick - 1) * 40, true, Some(cursor), false, none, 1024, 768);
}

// MARK: - Parity

#[test]
fn every_oracle_frame_matches_pixel_for_pixel() {
    let frames = frames();
    assert_eq!(frames.len(), 300);
    let mut host = host(5);

    let (mut exact, mut mismatched, mut pixels, mut renders) = (0, 0usize, 0usize, 0);
    for frame in &frames {
        set_input(&mut host, frame.tick, (0.0, 0.0));
        let flags = host.step();
        renders += u32::from(flags & RENDERED != 0);
        let at = format!("tick {}", frame.tick);

        let pipeline = host.pipeline().unwrap();
        assert_eq!(i32::from(pipeline.rendered_alternate == Some(true)), frame.texture, "{at}");
        let b = pipeline.sprite.bounds;
        assert_eq!([b.min_x, b.min_y, b.max_x, b.max_y], frame.bounds, "bounds, {at}");
        // The log's `screen` is where the camera axis lands, not the sprite's corner.
        let origin = host.sprite_origin();
        assert_eq!([origin.0 - b.min_x, origin.1 - b.min_y], frame.screen, "origin, {at}");

        let (width, height, expected) = golden(&frame.file);
        assert_eq!(host.sprite_size(), (width, height), "size, {at}");
        let actual = host.sprite_rgba();
        assert_eq!(actual.len(), expected.len(), "{at}");
        let mut bad = 0;
        for (i, (a, e)) in actual.chunks_exact(4).zip(expected.chunks_exact(4)).enumerate() {
            // Colour under zero alpha is meaningless in the PNG.
            let same = if e[3] == 0 { a == [0, 0, 0, 0] } else { a == e };
            bad += usize::from(!same);
            let (x, y) = (i as i32 % width, i as i32 / width);
            assert_eq!(host.hit_test(x, y), a[3] != 0, "hit, {at}");
        }
        exact += u32::from(bad == 0);
        mismatched += bad;
        pixels += (width * height) as usize;
    }
    println!(
        "END-TO-END: {exact}/{} frames exact, {mismatched} mismatched of {pixels} pixels, {renders} renders",
        frames.len()
    );
    assert_eq!((exact, mismatched), (300, 0));
}

fn pipeline() -> Pipeline {
    let assets = Assets {
        parts: parse_bac(&resource("pepsiman.bac")).unwrap(),
        atlas: Atlas::new(
            parse_bmp(&resource("pepsi(blue).bmp")).unwrap(),
            Some(&parse_bmp(&resource("pepsi(blue)2.bmp")).unwrap()),
        )
        .unwrap(),
        config: parse_tbd(&read("assets/blue pepsi.tbd")).unwrap(),
        motion: parse_mot(&resource("figure.mot")).unwrap(),
        animations: clips().into_iter().map(|(n, d)| (n, parse_tra(&d).unwrap())).collect(),
    };
    assert_eq!(assets.atlas.alternate.len(), 2434);
    assert_eq!(assets.animations.len(), 30);
    Pipeline::new(assets, 5, 1).unwrap()
}

fn worst_error(actual: &[PartTransform], file: &str) -> f32 {
    let expected = read(file);
    assert_eq!(actual.len() * 48, expected.len(), "{file}");
    actual
        .iter()
        .flatten()
        .flatten()
        .zip(expected.chunks_exact(4))
        .map(|(&a, e)| {
            let delta = (a - f32::from_le_bytes([e[0], e[1], e[2], e[3]])).abs();
            if delta.is_nan() {
                f32::INFINITY
            } else {
                delta
            }
        })
        .fold(0.0, f32::max)
}

/// Local, model and world matrices of all 300 ticks, including the four blends.
#[test]
fn every_oracle_pose_matches_exactly() {
    let mut pipeline = pipeline();
    let mut worst = [0f32; 3];
    for frame in frames() {
        pipeline.step(&Input {
            now_ms: 100_000 + (frame.tick - 1) * 40,
            active: true,
            cursor: Some((0.0, 0.0)),
            screen_width: 1024.0,
            screen_height: 768.0,
            ..Input::default()
        });
        let current = pipeline.current_pose();

        let motion = &pipeline.engine.motion;
        let poses = &pipeline.poses;
        let t = motion.frame as f32;
        let blend;
        let animation = if motion.name() == INTERPOLATION {
            let b = motion.blend.as_ref().unwrap();
            blend = poses
                .blend(&b.source, b.source_frame, &b.target, b.target_frame, b.length)
                .unwrap();
            &blend
        } else {
            poses.animation(motion.name()).unwrap()
        };
        let base = format!("oracle/poses/{}", frame.file);
        let errors = [
            worst_error(&poses.local_pose_of(animation, t), &format!("{base}.local.bin")),
            worst_error(&current, &format!("{base}.model.bin")),
            worst_error(
                &poses.world_pose_of(animation, t, motion.heading as f32),
                &format!("{base}.bin"),
            ),
        ];
        for (w, e) in worst.iter_mut().zip(errors) {
            *w = w.max(e);
        }
    }
    println!("oracle max matrix error: local {}, model {}, world {}", worst[0], worst[1], worst[2]);
    assert_eq!(worst, [0.0; 3]);
}

// MARK: - Behaviour the 300 frames never reach

/// `ac8` swaps to the alternate face. The sprite keeps the old face for exactly the tick of
/// the swap and shows the new one from the next tick.
#[test]
fn texture_swap_is_shown_one_tick_late() {
    let mut host = host(5);
    let mut tick = 0;
    let mut step = |host: &mut Host| {
        tick += 1;
        set_input(host, tick, (250.0, 250.0));
        host.step()
    };
    for _ in 0..60 {
        step(&mut host);
    }
    host.push_trick_command(u32::from(b's'));
    assert_ne!(step(&mut host) & SOUND_READY, 0);
    assert_eq!(host.sound(), "pusyu");

    let swapped = |h: &Host| h.pipeline().unwrap().engine.motion.texture_index == 1;
    let shown = |h: &Host| h.pipeline().unwrap().rendered_alternate;
    for _ in 0..200 {
        if swapped(&host) {
            break;
        }
        step(&mut host);
    }
    assert!(swapped(&host));
    assert_eq!(shown(&host), Some(false), "the swap tick still shows the old face");
    assert_ne!(step(&mut host) & RENDERED, 0);
    assert_eq!(shown(&host), Some(true));
}

#[test]
fn static_can_needs_no_redraw() {
    let mut host = host(5);
    let mut tick = 0;
    let mut step = |host: &mut Host| {
        tick += 1;
        set_input(host, tick, (250.0, 250.0));
        host.step()
    };
    for _ in 0..60 {
        step(&mut host);
    }
    host.push_trick_command(u32::from(b'c'));
    for _ in 0..300 {
        step(&mut host);
        if host.pipeline().unwrap().engine.motion.name() == "ac9" {
            break;
        }
    }
    assert_eq!(host.pipeline().unwrap().engine.motion.name(), "ac9");
    step(&mut host);
    let idle = (0..20).filter(|_| step(&mut host) & (RENDERED | MOVED) == 0).count();
    assert!(idle > 0);
}

#[test]
fn size_requests_clamp_and_report() {
    let mut host = host(5);
    set_input(&mut host, 1, (0.0, 0.0));
    let first = host.step();
    assert_eq!(first, RENDERED | MOVED | SOUND_READY | SIZE_CHANGED);
    assert_eq!(host.sound(), "start");
    let large = host.sprite_size();

    host.request_size_step(-7);
    set_input(&mut host, 2, (0.0, 0.0));
    assert_ne!(host.step() & SIZE_CHANGED, 0);
    assert_eq!(host.size_step(), 1);
    assert!(host.sprite_size().1 < large.1);
    assert_eq!(host.sound(), "", "a silent tick clears the sound");

    set_input(&mut host, 3, (0.0, 0.0));
    assert_eq!(host.step() & SIZE_CHANGED, 0);
    assert!(!host.hit_test(-1, 0) && !host.hit_test(0, host.sprite_size().1));
}

#[test]
fn damaged_input_is_rejected_without_panicking() {
    let mut host = Host::default();
    assert_eq!(host.step(), 0);
    assert_eq!((host.sprite_size(), host.size_step()), ((0, 0), 0));
    assert!(host.init_engine(5, 1, 1024, 768).is_err());

    let tra = resource("ac16.TRA");
    for (good, load) in [
        (resource("pepsiman.bac"), Host::load_bac as fn(&mut Host, &[u8]) -> _),
        (resource("figure.mot"), Host::load_mot),
        (read("assets/blue pepsi.tbd"), Host::load_tbd),
    ] {
        assert!(load(&mut host, b"").is_err());
        assert!(load(&mut host, b"garbage garbage garbage garbage").is_err());
        // Truncation may leave a valid prefix of a text file, but must never panic.
        for len in (0..good.len()).step_by(97) {
            let _ = load(&mut host, &good[..len]);
        }
    }
    for len in 0..tra.len().min(400) {
        assert!(host.load_tra(b"ac16", &tra[..len]).is_err());
    }
    let bmp = resource("pepsi(blue).bmp");
    assert!(host.load_bmp(0, &bmp[..bmp.len() / 2]).is_err());
    assert!(host.load_bmp(2, &bmp).is_err());
}
