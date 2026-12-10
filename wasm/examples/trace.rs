//! Replays an input script (stdin) and prints what the ABI would expose after each tick.
//! Used by `tests/differential.ts`.

use std::io::{BufRead, Write};
use std::path::Path;

use pepsi_wasm::host::Host;

fn main() {
    let assets = Path::new(env!("CARGO_MANIFEST_DIR")).join("../assets");
    let resources = assets.join("blue pepsi");
    let read = |p: std::path::PathBuf| std::fs::read(p).unwrap();

    let mut host = Host::default();
    host.load_bac(&read(resources.join("pepsiman.bac"))).unwrap();
    host.load_bmp(0, &read(resources.join("pepsi(blue).bmp"))).unwrap();
    host.load_bmp(1, &read(resources.join("pepsi(blue)2.bmp"))).unwrap();
    host.load_tbd(&read(assets.join("blue pepsi.tbd"))).unwrap();
    host.load_mot(&read(resources.join("figure.mot"))).unwrap();
    for entry in std::fs::read_dir(&resources).unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_some_and(|x| x.eq_ignore_ascii_case("tra")) {
            let name = path.file_stem().unwrap().to_str().unwrap().to_owned();
            host.load_tra(name.as_bytes(), &read(path)).unwrap();
        }
    }

    let mut lines = std::io::stdin().lock().lines().map(Result::unwrap);
    let seed = lines.next().unwrap().parse().unwrap();
    host.init_engine(5, seed, 1024, 768).unwrap();

    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for line in lines {
        // now active has_cursor cx cy dragging dx dy w h command char size
        let v: Vec<f64> = line.split(' ').map(|n| n.parse().unwrap()).collect();
        if v[10] != 0.0 {
            host.push_trick_command(v[10] as u32);
        }
        if v[11] != 0.0 {
            host.push_char(v[11] as u32);
        }
        if v[12] != 0.0 {
            host.request_size_step(v[12] as i32);
        }
        host.set_input(
            v[0] as u64,
            v[1] != 0.0,
            (v[2] != 0.0).then_some((v[3], v[4])),
            v[5] != 0.0,
            (v[6], v[7]),
            v[8] as i32,
            v[9] as i32,
        );
        let flags = host.step();
        // FNV-1a over the visible frame.
        let hash = host
            .sprite_rgba()
            .iter()
            .fold(0x811c9dc5u32, |h, &b| (h ^ b as u32).wrapping_mul(0x0100_0193));
        let (w, h) = host.sprite_size();
        let (ox, oy) = host.sprite_origin();
        let (x, y) = host.character();
        writeln!(
            out,
            "{flags} {w}x{h} {ox},{oy} {:016x} {:016x} {hash:08x} {} {}",
            x.to_bits(),
            y.to_bits(),
            host.size_step(),
            if host.sound().is_empty() { "-" } else { host.sound() },
        )
        .unwrap();
    }
}
