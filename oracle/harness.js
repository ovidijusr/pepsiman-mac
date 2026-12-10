// Deterministic oracle: side-effect guards, virtual clock, fixed RNG, per-tick frame + pose capture.
// Addresses are for the fixed-base (no ASLR) 'blue pepsi.exe'; see re/MAP.md.
const exe = Process.enumerateModules()[0];
if (exe.base.toUInt32() !== 0x400000) throw new Error('unexpected exe base ' + exe.base);
const va = a => ptr(a);
const inExe = p => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const exp = (m, n) => Process.getModuleByName(m).findExportByName(n);

const cfg = {ticks: 300, periodMs: 40, clockBase: 100000, seed: 1};
let tick = 0, inTick = false, vnow = cfg.clockBase, seed = cfg.seed >>> 0;
let captured = 0, done = false, texture = 0, motionPrev = null, stateTick = 0;
const ev = (type, o, data) => send(Object.assign({t: 'ev', type, tick, vms: vnow - cfg.clockBase}, o), data);

// ---- guards: nothing persistent, nothing audible, nothing in the user's tray ----
const guards = [];
function deny(mod, name, ret, argc, only, onBlock) {
  const a = exp(mod, name); if (!a) return;
  const types = Array(argc).fill('pointer');
  const orig = new NativeFunction(a, 'int', types, 'stdcall');
  Interceptor.replace(a, new NativeCallback(function (...args) {
    if (only && !only(args)) return orig(...args);
    if (onBlock) onBlock(args); else ev('blocked', {api: name});
    return ret;
  }, 'int', types, 'stdcall'));
  guards.push(name);
}
for (const s of ['A', 'W']) {
  deny('advapi32.dll', 'RegSetValueEx' + s, 5, 6);
  deny('advapi32.dll', 'RegSetValue' + s, 5, 5);
  deny('advapi32.dll', 'RegCreateKeyEx' + s, 5, 9);
  deny('advapi32.dll', 'RegCreateKey' + s, 5, 3);
  deny('advapi32.dll', 'RegDeleteKey' + s, 5, 2);
  deny('advapi32.dll', 'RegDeleteValue' + s, 5, 2);
  deny('kernel32.dll', 'WritePrivateProfileString' + s, 1, 4);
  deny('kernel32.dll', 'WriteProfileString' + s, 1, 3);
  deny('user32.dll', 'ChangeDisplaySettings' + s, -1, 2);
  deny('user32.dll', 'ChangeDisplaySettingsEx' + s, -1, 5);
  deny('user32.dll', 'SystemParametersInfo' + s, 0, 4,
       a => [0x0f,0x11,0x14,0x15,0x2a,0x2f,0x57,0x1001,0x1003].includes(a[0].toUInt32()) || a[3].toUInt32() !== 0);
  deny('shell32.dll', 'Shell_NotifyIcon' + s, 1, 2);
  deny('shell32.dll', 'ShellExecute' + s, 2, 6);
}
// PlaySound is logged and swallowed.
const motionName = () => {
  const m = va(0x458820).add(0x184).readPointer();
  return m.isNull() ? null : m.add(4).readPointer().readAnsiString();
};
for (const s of ['A', 'W']) deny('winmm.dll', 'PlaySound' + s, 1, 3, null, a => {
  const flags = a[2].toUInt32(), o = {flags, motion: inTick ? motionName() : null};
  if (a[0].isNull()) o.sound = null;
  else if (flags & 4) o.wavBytes = a[0].add(4).readU32() + 8;   // SND_MEMORY: RIFF size
  else o.sound = s === 'A' ? a[0].readAnsiString() : a[0].readUtf16String();
  ev('PlaySound', o);
});
send({t: 'guards', list: guards});

// ---- virtual clock ----
// Patch the exe's import slot rather than winmm itself: no caller filtering, and system DLLs keep real time.
// (Filtering by return address breaks when a hooked prologue contains the call, as at 0x4102c0.)
// The exe does not import GetTickCount.
const timeSlot = va(0x45ed80);
if (!timeSlot.readPointer().equals(exp('winmm.dll', 'timeGetTime'))) throw new Error('timeGetTime import slot not bound');
const clock = new NativeCallback(() => vnow, 'uint', [], 'stdcall');
Memory.protect(timeSlot, 4, 'rw-');
timeSlot.writePointer(clock);
const realTime = new NativeFunction(exp('kernel32.dll', 'QueryPerformanceCounter'), 'int', ['pointer'], 'stdcall');
const qpf = Memory.alloc(8), qpc = Memory.alloc(8);
new NativeFunction(exp('kernel32.dll', 'QueryPerformanceFrequency'), 'int', ['pointer'], 'stdcall')(qpf);
const realMs = () => { realTime(qpc); return qpc.readS64().toNumber() * 1000 / qpf.readS64().toNumber(); };

// ---- static CRT rand(): MSVC LCG with a fixed seed ----
Interceptor.replace(va(0x412c40), new NativeCallback(function () {
  seed = (Math.imul(seed, 214013) + 2531011) >>> 0;
  const r = (seed >>> 16) & 0x7fff;
  ev('rand', {value: r, caller: this.returnAddress.toString()});
  return r;
}, 'int', [], 'mscdecl'));

// The mascot chases the cursor, so it is a simulation input: pin it to desktop (0,0).
const gcp = exp('user32.dll', 'GetCursorPos'), gcpOrig = new NativeFunction(gcp, 'int', ['pointer'], 'stdcall');
Interceptor.replace(gcp, new NativeCallback(function (p) {
  if (!inExe(this.returnAddress)) return gcpOrig(p);
  p.writeS32(0); p.add(4).writeS32(0); return 1;
}, 'int', ['pointer'], 'stdcall'));

// ---- observers ----
Interceptor.attach(exp('kernel32.dll', 'GetProcAddress'), {
  onEnter(a) { this.n = a[1].compare(ptr(0x10000)) > 0 ? a[1].readAnsiString() : null; },
  onLeave(r) { if (['KeyProc', 'MouseProc', 'MsgProc'].includes(this.n)) ev('GetProcAddress', {name: this.n, result: r.toString()}); }
});
Interceptor.attach(exp('kernel32.dll', 'LoadLibraryA'), {
  onEnter(a) { this.n = inExe(this.returnAddress) ? a[0].readAnsiString() : null; },
  onLeave(r) { if (this.n) ev('LoadLibrary', {name: this.n, result: r.toString()}); }
});
Interceptor.attach(exp('user32.dll', 'SetWindowsHookExA'), {
  onEnter(a) { this.o = inExe(this.returnAddress) ? {id: a[0].toInt32(), proc: a[1].toString()} : null; },
  onLeave(r) { if (this.o) ev('SetWindowsHookEx', Object.assign(this.o, {result: r.toString()})); }
});
Interceptor.attach(exp('user32.dll', 'GetAsyncKeyState'), {
  onEnter(a) { if (inExe(this.returnAddress)) ev('GetAsyncKeyState', {vk: a[0].toInt32()}); }
});
Interceptor.attach(exp('user32.dll', 'MessageBoxA'), {onEnter(a) { ev('MessageBox', {text: a[1].readAnsiString()}); }});

let lastReal = null, pendingDt = null, sleepMs = null;
Interceptor.attach(va(0x4102c0), {                       // ElapsedMs; 0x40ff20 = the OnIdle call
  onEnter() { this.idle = this.returnAddress.equals(va(0x40ff20)); },
  onLeave(r) { if (this.idle) pendingDt = r.toInt32(); }
});
Interceptor.attach(exp('kernel32.dll', 'Sleep'), {
  onEnter(a) { if (this.returnAddress.equals(va(0x40ff61))) sleepMs = a[0].toInt32(); }
});
Interceptor.attach(va(0x40d3b0), {onEnter(a) { texture = a[0].toInt32(); ev('SetTexture', {index: texture}); }});
Interceptor.attach(va(0x409ef0), {onEnter(a) { ev('RequestMotion', {name: a[0].readAnsiString()}); }});

Interceptor.attach(va(0x40c0b0), {
  onEnter() {
    inTick = true; tick++;
    if (!timeSlot.readPointer().equals(clock)) throw new Error('clock patch lost');
    if (pendingDt !== null && pendingDt !== (tick === 1 ? 0 : cfg.periodMs)) throw new Error(`tick ${tick}: virtual dt ${pendingDt}`);
    const now = realMs();
    ev('tick', {virtualDt: pendingDt, sleepMs, realDtMs: lastReal === null ? null : +(now - lastReal).toFixed(2)});
    lastReal = now;
  },
  onLeave() { inTick = false; vnow += cfg.periodMs; }
});

// ---- capture: at the SRCPAINT blit the sprite, mask and matrices of this tick are all final ----
const getWorld = new NativeFunction(va(0x401b50), 'pointer', ['pointer', 'pointer'], 'thiscall');
const getModel = new NativeFunction(va(0x401d90), 'pointer', ['pointer', 'pointer'], 'thiscall');
const getColors = new NativeFunction(exp('gdi32.dll', 'GetDIBColorTable'), 'uint', ['pointer', 'uint', 'uint', 'pointer'], 'stdcall');
const mat = Memory.alloc(48), colors = Memory.alloc(1024);

// Game layout is 9 rotation floats (row-major) then translation; output is row-major 3x4.
function put(out, i, p) {
  for (let r = 0; r < 3; r++) {
    for (let c = 0; c < 3; c++) out.setFloat32(i * 48 + (r * 4 + c) * 4, p.add((r * 3 + c) * 4).readFloat(), true);
    out.setFloat32(i * 48 + (r * 4 + 3) * 4, p.add((9 + r) * 4).readFloat(), true);
  }
}
const mat34 = p => { const b = new ArrayBuffer(48); put(new DataView(b), 0, p); return Array.from(new Float32Array(b)); };
let described = false;

function capture(srcDC, w, h) {
  const ch = va(0x458820);
  const model = ch.add(0x134).readPointer();
  const n = model.add(0xa0).readU32(), parts = model.add(0xa4).readPointer();
  const pitch = ch.add(0x2c0).readS32(), bufH = ch.add(0x2c4).readS32();
  if (w <= 0 || h <= 0 || w > pitch || h > bufH) { ev('skipFrame', {w, h, pitch, bufH}); return; }

  // Invalidate cached world/model matrices so every one is recomputed from the current locals.
  for (let i = 0; i < n; i++) { const p = parts.add(i * 0xe0); p.add(0x38).writeU32(0); p.add(0x6c).writeU32(0); }
  const buf = [0, 1, 2].map(() => new ArrayBuffer(n * 48)), [world, local, modelM] = buf.map(b => new DataView(b));
  for (let i = 0; i < n; i++) {
    const p = parts.add(i * 0xe0);
    put(local, i, p.add(8));
    getWorld(p, mat); put(world, i, mat);
    getModel(p, mat); put(modelM, i, mat);
  }

  if (!described) {
    described = true;
    const list = [];
    for (let i = 0; i < n; i++) {
      const p = parts.add(i * 0xe0), parent = p.readPointer();
      const off = parent.isNull() ? -1 : parent.sub(parts).toInt32();
      const name = p.add(0xb0).readPointer();
      list.push({i, name: name.isNull() ? '' : name.readAnsiString(),
                 parent: off >= 0 && off < n * 0xe0 && off % 0xe0 === 0 ? off / 0xe0 : -1});
    }
    getWorld(ch.add(0x3c), mat);
    send({t: 'info', parts: list, camera: mat34(mat), screenScale: va(0x455178).readDouble(),
          subSteps: va(0x455180).readS32(), desktop: [va(0x455184).readS32(), va(0x455188).readS32()],
          buffer: [pitch, bufH], keyIndex: ch.add(0x328).readU8(), cfg});
  }

  const sp = ch.add(0x318).readPointer(), mp = ch.add(0x31c).readPointer();
  const idx = new Uint8Array(w * h), msk = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    idx.set(new Uint8Array(sp.add(y * pitch).readByteArray(w)), y * w);
    msk.set(new Uint8Array(mp.add(y * pitch).readByteArray(w)), y * w);
  }
  if (getColors(srcDC, 0, 256, colors) !== 256) throw new Error('GetDIBColorTable failed');

  const motion = motionName();
  const mc = ch.add(0x130), motionFrame = mc.add(0x60).readDouble();
  stateTick = motion === motionPrev ? stateTick + 1 : 0; motionPrev = motion;
  // Single blob: indices, mask, palette (BGRX), world, local, model.
  const blob = new Uint8Array(w * h * 2 + 1024 + n * 48 * 3);
  let o = 0;
  for (const part of [idx, msk, new Uint8Array(colors.readByteArray(1024)), ...buf.map(b => new Uint8Array(b))]) {
    blob.set(part, o); o += part.length;
  }
  getWorld(model, mat);
  send({t: 'frame', tick, motion, stateTick, motionFrame, w, h, parts: n, texture,
        vms: vnow - cfg.clockBase,
        heading: mc.add(0x20).readDouble(), x: mc.add(0x10).readDouble(), y: mc.add(0x18).readDouble(),
        // Projected bounds in camera pixels, and where the frame lands on the desktop.
        bounds: [0, 4, 8, 12].map(k => ch.add(0x120 + k).readS32()),
        screen: [ch.add(0x320).readS32(), ch.add(0x324).readS32()],
        // Chase input: theApp+0xe70 follow-cursor flag, +0xe78/+0xe7c target point.
        follow: va(0x4595d0).readS32(), target: [va(0x4595d8).readS32(), va(0x4595dc).readS32()],
        root: mat34(mat)}, blob.buffer);
  if (++captured >= cfg.ticks) { done = true; send({t: 'done', captured, ticks: tick}); }
}

Interceptor.attach(exp('gdi32.dll', 'BitBlt'), {
  onEnter(a) {
    if (done || !inExe(this.returnAddress) || a[8].toUInt32() !== 0xee0086) return;
    if (!inTick) { ev('renderOutsideTick', {}); return; }
    capture(a[5], a[3].toInt32(), a[4].toInt32());
  }
});
