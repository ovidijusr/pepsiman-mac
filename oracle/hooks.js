// Guards (deny side effects) first, then observers. Loaded while the game is still suspended.
const fn = (m, n) => Process.getModuleByName(m).findExportByName(n);
const guarded = [];
function deny(mod, name, ret, argc, only) {
  const a = fn(mod, name); if (!a) return;
  const types = Array(argc).fill('pointer');
  const orig = new NativeFunction(a, 'int', types, 'stdcall');
  Interceptor.replace(a, new NativeCallback(function (...args) {
    if (only && !only(args)) return orig(...args);
    send({t: 'blocked', api: name});
    return ret;
  }, 'int', types, 'stdcall'));
  guarded.push(name);
}
for (const s of ['A', 'W']) {
  deny('advapi32.dll', 'RegSetValueEx' + s, 5, 6);
  deny('advapi32.dll', 'RegSetValue' + s, 5, 5);
  deny('advapi32.dll', 'RegCreateKeyEx' + s, 5, 9);
  deny('advapi32.dll', 'RegCreateKey' + s, 5, 3);
  deny('advapi32.dll', 'RegDeleteKey' + s, 5, 2);
  deny('advapi32.dll', 'RegDeleteValue' + s, 5, 2);
  deny('user32.dll', 'ChangeDisplaySettings' + s, -1, 2);
  deny('user32.dll', 'ChangeDisplaySettingsEx' + s, -1, 5);
  // SPI_SET* actions only; reads pass through.
  deny('user32.dll', 'SystemParametersInfo' + s, 0, 4,
       a => [0x0f,0x11,0x14,0x15,0x2a,0x2f,0x57,0x1001,0x1003].includes(a[0].toUInt32()) || a[3].toUInt32() !== 0);
  deny('shell32.dll', 'Shell_NotifyIcon' + s, 1, 2);
  deny('shell32.dll', 'ShellExecute' + s, 2, 6);
}
send({t: 'guards', list: guarded});

const gdi = (n, r, a) => new NativeFunction(fn('gdi32.dll', n), r, a, 'stdcall');
const GetCurrentObject = gdi('GetCurrentObject', 'pointer', ['pointer', 'uint']);
const GetObjectW = gdi('GetObjectW', 'int', ['pointer', 'int', 'pointer']);
const GetDIBits = gdi('GetDIBits', 'int', ['pointer','pointer','uint','uint','pointer','pointer','uint']);
const GetObjectType = gdi('GetObjectType', 'uint', ['pointer']);
const DCT = {1: 'screenDC', 3: 'windowDC', 10: 'memDC', 12: 'metaDC'};
const counts = {}, last = {}; let sent = 0, busy = false;
const hit = k => counts[k] = (counts[k] || 0) + 1;

function grab(hdc, api, sx, sy, cw, ch) {
  if (busy || sent >= 24 || Date.now() - (last[api] || 0) < 1500) return;
  busy = true;
  try {
    const bmp = GetCurrentObject(hdc, 7), bm = Memory.alloc(24);
    if (bmp.isNull() || !GetObjectW(bmp, 24, bm)) return;
    const w = bm.add(4).readS32(), h = Math.abs(bm.add(8).readS32());
    if (w < 32 || h < 32 || w > 4096 || h > 4096) return;
    const bi = Memory.alloc(40 + 1024);
    bi.writeU32(40); bi.add(4).writeS32(w); bi.add(8).writeS32(-h);
    bi.add(12).writeU16(1); bi.add(14).writeU16(32);
    const px = Memory.alloc(w * h * 4);
    if (GetDIBits(hdc, bmp, 0, h, px, bi, 0) !== h) return;
    if (sx < 0 || sy < 0 || sx + cw > w || sy + ch > h) return;
    sent++; last[api] = Date.now();
    const out = new Uint8Array(cw * ch * 4);
    for (let y = 0; y < ch; y++)
      out.set(new Uint8Array(px.add(((sy + y) * w + sx) * 4).readByteArray(cw * 4)), y * cw * 4);
    send({t: 'frame', kind: api, api: `${api} src=(${sx},${sy}) of ${w}x${h}`, w: cw, h: ch, bpp: bm.add(18).readU16()}, out.buffer);
  } finally { busy = false; }
}
function observe(mod, name, cb) {
  const a = fn(mod, name); if (a) Interceptor.attach(a, {onEnter: cb});
}
observe('gdi32.dll', 'BitBlt', function (a) {
  const w = a[3].toInt32(), h = a[4].toInt32();
  const dst = DCT[GetObjectType(a[0])] || '?';
  hit(`BitBlt ${w}x${h} rop=0x${a[8].toUInt32().toString(16)} ->${dst}`);
  // Composite inputs are clean even when the presented frame has trails: AND = mask, PAINT = sprite.
  const rop = a[8].toUInt32(), layer = rop === 0x8800c6 ? 'mask' : rop === 0xee0086 ? 'sprite' : null;
  const kind = layer || (dst === 'windowDC' ? 'present' : null);
  if (kind && h >= 100 && !a[5].isNull()) grab(a[5], kind, a[6].toInt32(), a[7].toInt32(), w, h);
});
observe('gdi32.dll', 'StretchBlt', a => hit(`StretchBlt ${a[3].toInt32()}x${a[4].toInt32()}`));
for (const n of ['StretchDIBits', 'SetDIBitsToDevice'])
  observe('gdi32.dll', n, function (a) {
    const bi = a[10];
    const k = n === 'StretchDIBits'
      ? `${n} dst=${a[3].toInt32()}x${a[4].toInt32()} src=${a[7].toInt32()}x${a[8].toInt32()}`
      : `${n} ${a[3].toInt32()}x${a[4].toInt32()}`;
    hit(k + ` bpp=${bi.isNull() ? '?' : bi.add(14).readU16()}`);
  });
observe('winmm.dll', 'timeGetTime', () => hit('timeGetTime'));
observe('user32.dll', 'MessageBoxA', a => send({t: 'msgbox', text: a[1].readAnsiString(), cap: a[2].isNull() ? '' : a[2].readAnsiString()}));
observe('kernel32.dll', 'ExitProcess', a => send({t: 'exit', code: a[0].toInt32(), counts}));
setInterval(() => send({t: 'counts', counts}), 1000);
