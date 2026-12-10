"""Bounded oracle probe: private desktop, kill-on-close job, guards before first instruction."""
import ctypes as C, json, sys, threading, time
from ctypes import wintypes as W
from pathlib import Path
import frida
from PIL import Image

RUN = Path(r'C:\Users\ovis1\pepsi\run'); OUT = Path(r'C:\Users\ovis1\pepsi\probe'); OUT.mkdir(exist_ok=True)
LIFETIME = 15.0
u = C.WinDLL('user32', use_last_error=True); g = C.WinDLL('gdi32', use_last_error=True)
k = C.WinDLL('kernel32', use_last_error=True)
def sig(f, res, *args): f.restype = res; f.argtypes = list(args)
H, D, B, I, P, S = W.HANDLE, W.DWORD, W.BOOL, C.c_int, C.c_void_p, W.LPCWSTR
sig(u.CreateDesktopW, H, S, S, P, D, D, P); sig(u.OpenDesktopW, H, S, D, B, D)
sig(u.CloseDesktop, B, H); sig(u.SetThreadDesktop, B, H)
sig(u.GetProcessWindowStation, H); sig(u.GetUserObjectInformationW, B, H, I, P, D, P)
sig(k.CreateJobObjectW, H, P, S); sig(k.SetInformationJobObject, B, H, I, P, D)
sig(k.AssignProcessToJobObject, B, H, H); sig(k.ResumeThread, D, H); sig(k.CloseHandle, B, H)
sig(k.TerminateProcess, B, H, W.UINT); sig(k.WaitForSingleObject, D, H, D)
sig(k.GetExitCodeProcess, B, H, P); sig(k.ProcessIdToSessionId, B, D, P)
CB = C.WINFUNCTYPE(B, W.HWND, W.LPARAM)
sig(u.EnumWindows, B, CB, W.LPARAM); sig(u.EnumChildWindows, B, W.HWND, CB, W.LPARAM)
sig(u.GetWindowThreadProcessId, D, W.HWND, P); sig(u.GetWindowTextW, I, W.HWND, W.LPWSTR, I)
sig(u.GetClassNameW, I, W.HWND, W.LPWSTR, I); sig(u.GetWindowRect, B, W.HWND, P)
sig(u.IsWindowVisible, B, W.HWND); sig(u.GetDC, H, W.HWND); sig(u.ReleaseDC, I, W.HWND, H)
sig(u.PrintWindow, B, W.HWND, H, W.UINT)
sig(g.CreateCompatibleDC, H, H); sig(g.CreateCompatibleBitmap, H, H, I, I); sig(g.SelectObject, H, H, H)
sig(g.DeleteObject, B, H); sig(g.DeleteDC, B, H); sig(g.GetDIBits, I, H, H, W.UINT, W.UINT, P, P, W.UINT)

class SI(C.Structure):
    _fields_ = [('cb', D), ('r', S), ('lpDesktop', W.LPWSTR), ('t', S)] + [(n, D) for n in 'x y xs ys xc yc fa flags'.split()] + \
               [('show', W.WORD), ('cb2', W.WORD), ('r2', P), ('i', H), ('o', H), ('e', H)]
class PI(C.Structure): _fields_ = [('hProcess', H), ('hThread', H), ('pid', D), ('tid', D)]
class BASIC(C.Structure):
    _fields_ = [('a', C.c_int64), ('b', C.c_int64), ('flags', D), ('c', C.c_size_t), ('d', C.c_size_t), ('e', D), ('f', C.c_size_t), ('g', D), ('h', D)]
class EXT(C.Structure): _fields_ = [('basic', BASIC), ('io', C.c_uint64 * 6), ('m', C.c_size_t * 4)]
sig(k.CreateProcessW, B, S, W.LPWSTR, P, P, B, D, P, S, P, P)

def log(*a): print(f'[{time.monotonic()-T0:6.2f}]', *a, flush=True)
T0 = time.monotonic()

def obj_name(h):
    b = C.create_unicode_buffer(256); u.GetUserObjectInformationW(h, 2, b, C.sizeof(b), None); return b.value

def save_bgrx(path, w, h, data):
    im = Image.frombuffer('RGB', (w, h), data, 'raw', 'BGRX', 0, 1); im.save(path)
    return len(im.getcolors(w * h) or [])

frames, state = [], {'counts': {}}
def on_message(m, data):
    if m['type'] != 'send': log('SCRIPT-ERROR', m.get('description'), m.get('lineNumber')); return
    p = m['payload']; t = p['t']
    if t == 'frame':
        path = OUT / f'blit_{len(frames):02}_{p["kind"]}_{p["w"]}x{p["h"]}.png'
        colors = save_bgrx(path, p['w'], p['h'], data)
        frames.append((colors, p['w'] * p['h'], path))
        log('frame', path.name, p['api'], f'srcbpp={p["bpp"]} colors={colors}')
    elif t == 'counts': state['counts'] = p['counts']
    else:
        if t == 'exit': state['counts'] = p.pop('counts')
        log(json.dumps(p))

def windows_report(desk, pid, capture):
    """Runs on a fresh thread so SetThreadDesktop is legal. No input is sent."""
    if not u.SetThreadDesktop(desk): log('SetThreadDesktop err', C.get_last_error()); return
    def text(h): b = C.create_unicode_buffer(512); u.GetWindowTextW(h, b, 512); return b.value
    def cls(h): b = C.create_unicode_buffer(256); u.GetClassNameW(h, b, 256); return b.value
    found = []
    @CB
    def child(h, _):
        if text(h): log('   child', cls(h), repr(text(h)))
        return True
    @CB
    def top(h, _):
        o = D(); u.GetWindowThreadProcessId(h, C.byref(o))
        if o.value == pid:
            r = W.RECT(); u.GetWindowRect(h, C.byref(r)); v = u.IsWindowVisible(h)
            w, ht = r.right - r.left, r.bottom - r.top
            log(f' window class={cls(h)!r} title={text(h)!r} visible={v} pos=({r.left},{r.top}) size={w}x{ht}')
            u.EnumChildWindows(h, child, 0)
            if v and w > 0 and ht > 0: found.append((h, w, ht))
        return True
    u.EnumWindows(top, 0)
    if not capture: return
    for n, (h, w, ht) in enumerate(sorted(found, key=lambda x: -x[1] * x[2])[:3]):
        screen = u.GetDC(h); dc = g.CreateCompatibleDC(screen); bmp = g.CreateCompatibleBitmap(screen, w, ht)
        old = g.SelectObject(dc, bmp); ok = u.PrintWindow(h, dc, 0); g.SelectObject(dc, old)
        hdr = C.create_string_buffer(1064)
        C.memmove(hdr, bytes(D(40)) + bytes(W.LONG(w)) + bytes(W.LONG(-ht)) + bytes(W.WORD(1)) + bytes(W.WORD(32)), 16)
        buf = C.create_string_buffer(w * ht * 4); lines = g.GetDIBits(dc, bmp, 0, ht, buf, hdr, 0)
        if lines == ht:
            colors = save_bgrx(OUT / f'print_{n}_{w}x{ht}.png', w, ht, buf.raw)
            log(f' PrintWindow ok={ok} window#{n} {w}x{ht} colors={colors}')
        else: log(f' PrintWindow failed ok={ok} lines={lines}')
        g.DeleteObject(bmp); g.DeleteDC(dc); u.ReleaseDC(h, screen)

def on_desktop(*a):
    t = threading.Thread(target=windows_report, args=a); t.start(); t.join(5)

for old in OUT.glob('*.png'): old.unlink()
sess = D(); k.ProcessIdToSessionId(k.GetCurrentProcessId(), C.byref(sess))
name = f'pepsiprobe-{k.GetCurrentProcessId()}'
log(f'session={sess.value} winsta={obj_name(u.GetProcessWindowStation())} desktop={name}')
before = {p.name: p.stat().st_mtime for p in RUN.rglob('*')}
desk = u.CreateDesktopW(name, None, None, 0, 0x10000000, None)
assert desk, C.get_last_error()
job = k.CreateJobObjectW(None, None); lim = EXT(); lim.basic.flags = 0x2000  # KILL_ON_JOB_CLOSE
assert k.SetInformationJobObject(job, 9, C.byref(lim), C.sizeof(lim)), C.get_last_error()
si = SI(); si.cb = C.sizeof(si); si.lpDesktop = name; pi = PI()
assert k.CreateProcessW(str(RUN / 'blue pepsi.exe'), None, None, None, False, 4, None, str(RUN), C.byref(si), C.byref(pi)), C.get_last_error()
session = None
try:
    assert k.AssignProcessToJobObject(job, pi.hProcess), C.get_last_error()
    log('pid', pi.pid, '(suspended)')
    watchdog = threading.Timer(LIFETIME + 5, lambda: k.TerminateProcess(pi.hProcess, 99)); watchdog.daemon = True; watchdog.start()
    session = frida.attach(pi.pid)
    script = session.create_script(Path(__file__).with_name('hooks.js').read_text())
    script.on('message', on_message); script.load()
    log('frida attached, hooks loaded')
    k.ResumeThread(pi.hThread); start = time.monotonic(); marks = [2.0, 7.0, 13.0]
    while time.monotonic() - start < LIFETIME:
        if k.WaitForSingleObject(pi.hProcess, 100) == 0: log('process exited on its own'); break
        if marks and time.monotonic() - start >= marks[0]:
            log(f'alive at {marks.pop(0)}s'); on_desktop(desk, pi.pid, True)
finally:
    code = D(); alive = k.WaitForSingleObject(pi.hProcess, 0) != 0
    if alive: k.TerminateProcess(pi.hProcess, 0); k.WaitForSingleObject(pi.hProcess, 5000)
    k.GetExitCodeProcess(pi.hProcess, C.byref(code))
    log(f'alive_at_deadline={alive} exit_code={code.value} (0 after our TerminateProcess if alive)')
    time.sleep(0.5)
    for h in (pi.hThread, pi.hProcess, job): k.CloseHandle(h)
    log('CloseDesktop', u.CloseDesktop(desk))
    time.sleep(0.5)
    again = u.OpenDesktopW(name, 0, False, 1)
    log('desktop_gone', not again, '' if not again else '(still referenced)')
    if again: u.CloseDesktop(again)
    log('counts', json.dumps(dict(sorted(state['counts'].items(), key=lambda x: -x[1])[:20])))
    after = {p.name: p.stat().st_mtime for p in RUN.rglob('*')}
    log('run_dir_changes', [n for n in after if before.get(n) != after[n]])
    if frames:
        best = max(frames, key=lambda f: ('_sprite_' in f[2].name, f[0], f[1]))
        (OUT / 'probe_frame.png').write_bytes(best[2].read_bytes()); log('best_frame', best[2].name)
