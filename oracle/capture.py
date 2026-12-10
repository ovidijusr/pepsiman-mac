"""Run on rit10-desktop. Private desktop, kill-on-close job, <=30 s lifetime, guards before first instruction."""
import ctypes as C, json, re, shutil, subprocess, sys, threading, time
from ctypes import wintypes as W
from pathlib import Path
import frida
from PIL import Image

RUN = Path(r'C:\Users\ovis1\pepsi\run'); HERE = Path(__file__).resolve().parent
OUT = HERE / (sys.argv[1] if len(sys.argv) > 1 else 'out')
DEADLINE, WATCHDOG = 26.0, 29.0
EXE = 'blue pepsi.exe'

def running():
    out = subprocess.run(['tasklist', '/FI', f'IMAGENAME eq {EXE}', '/NH', '/FO', 'CSV'], capture_output=True, text=True).stdout
    return out.lower().count(f'"{EXE}"')

u = C.WinDLL('user32', use_last_error=True); k = C.WinDLL('kernel32', use_last_error=True)
def sig(f, res, *a): f.restype = res; f.argtypes = list(a)
H, D, B, I, P, S = W.HANDLE, W.DWORD, W.BOOL, C.c_int, C.c_void_p, W.LPCWSTR
sig(u.CreateDesktopW, H, S, S, P, D, D, P); sig(u.CloseDesktop, B, H)
sig(k.CreateJobObjectW, H, P, S); sig(k.SetInformationJobObject, B, H, I, P, D)
sig(k.AssignProcessToJobObject, B, H, H); sig(k.ResumeThread, D, H); sig(k.CloseHandle, B, H)
sig(k.TerminateProcess, B, H, W.UINT); sig(k.WaitForSingleObject, D, H, D)
sig(k.CreateProcessW, B, S, W.LPWSTR, P, P, B, D, P, S, P, P)
class SI(C.Structure):
    _fields_ = [('cb', D), ('r', S), ('lpDesktop', W.LPWSTR), ('t', S)] + [(n, D) for n in 'x y xs ys xc yc fa flags'.split()] + \
               [('show', W.WORD), ('cb2', W.WORD), ('r2', P), ('i', H), ('o', H), ('e', H)]
class PI(C.Structure): _fields_ = [('hProcess', H), ('hThread', H), ('pid', D), ('tid', D)]
class BASIC(C.Structure):
    _fields_ = [('a', C.c_int64), ('b', C.c_int64), ('flags', D), ('c', C.c_size_t), ('d', C.c_size_t), ('e', D), ('f', C.c_size_t), ('g', D), ('h', D)]
class EXT(C.Structure): _fields_ = [('basic', BASIC), ('io', C.c_uint64 * 6), ('m', C.c_size_t * 4)]

assert running() == 0, f'{EXE} is already running; refusing to start'
shutil.rmtree(OUT, ignore_errors=True)
for d in ('goldens', 'poses', 'logs'): (OUT / d).mkdir(parents=True)

events, frames, errors, guards = [], [], [], []
done = threading.Event()

def on_frame(p, data):
    w, h, n, tick = p['w'], p['h'], p['parts'], p['tick']
    state = re.sub(r'[^A-Za-z0-9_.-]', '_', p['motion'] or 'none')
    idx, mask = data[:w * h], data[w * h:2 * w * h]
    off = 2 * w * h
    pal = data[off:off + 1024]; off += 1024
    rgba = bytearray(w * h * 4)
    for i, (c, m) in enumerate(zip(idx, mask)):
        if m == 0:      # SRCAND with 0x00 clears the destination: the sprite pixel is opaque
            rgba[i * 4:i * 4 + 4] = bytes((pal[c * 4 + 2], pal[c * 4 + 1], pal[c * 4], 255))
        elif m != 255:
            errors.append(f'tick {tick}: mask byte {m}')
    for d in ('goldens', 'poses'): (OUT / d / state).mkdir(exist_ok=True)
    name = f'{tick:05}'
    Image.frombytes('RGBA', (w, h), bytes(rgba)).save(OUT / 'goldens' / state / f'{name}.png')
    for suffix in ('', '.local', '.model'):
        (OUT / 'poses' / state / f'{name}{suffix}.bin').write_bytes(data[off:off + n * 48]); off += n * 48
    if not frames: (OUT / 'logs' / 'palette.bgrx').write_bytes(pal)
    meta = {k_: v for k_, v in p.items() if k_ != 't'}
    meta.update(state=state, file=f'{state}/{name}', opaque=mask.count(0))
    frames.append(meta)

def on_message(m, data):
    try:
        if m['type'] != 'send':
            errors.append(f"{m.get('description')} (line {m.get('lineNumber')})"); return
        p = m['payload']
        if p['t'] == 'frame': on_frame(p, data)
        elif p['t'] == 'ev': events.append({k_: v for k_, v in p.items() if k_ != 't'})
        elif p['t'] == 'guards': guards.extend(p['list'])
        elif p['t'] == 'info': (OUT / 'logs' / 'info.json').write_text(json.dumps({k_: v for k_, v in p.items() if k_ != 't'}, indent=1))
        elif p['t'] == 'done': done.set()
    except Exception as e:
        errors.append(repr(e))

name = f'pepsioracle-{k.GetCurrentProcessId()}'
desk = u.CreateDesktopW(name, None, None, 0, 0x10000000, None); assert desk, C.get_last_error()
job = k.CreateJobObjectW(None, None); lim = EXT(); lim.basic.flags = 0x2000  # KILL_ON_JOB_CLOSE
assert k.SetInformationJobObject(job, 9, C.byref(lim), C.sizeof(lim)), C.get_last_error()
si = SI(); si.cb = C.sizeof(si); si.lpDesktop = name; pi = PI()
assert k.CreateProcessW(str(RUN / EXE), None, None, None, False, 4, None, str(RUN), C.byref(si), C.byref(pi)), C.get_last_error()
why = 'setup failed'
try:
    assert k.AssignProcessToJobObject(job, pi.hProcess), C.get_last_error()
    watchdog = threading.Timer(WATCHDOG, lambda: k.TerminateProcess(pi.hProcess, 99)); watchdog.daemon = True; watchdog.start()
    start = time.monotonic()
    session = frida.attach(pi.pid)
    script = session.create_script((HERE / 'harness.js').read_text())
    script.on('message', on_message); script.load()
    deadline = time.monotonic() + 1
    while not guards and not errors and time.monotonic() < deadline: time.sleep(0.01)
    # Never resume without the safety guards in place.
    assert {'Shell_NotifyIconA', 'RegSetValueExA', 'PlaySoundA'} <= set(guards) and not errors, f'guards={guards} errors={errors}'
    k.ResumeThread(pi.hThread)
    why = 'deadline'
    while time.monotonic() - start < DEADLINE:
        if done.wait(0.05): why = 'done'; break
        if errors: why = 'script error'; break
        if k.WaitForSingleObject(pi.hProcess, 0) == 0: why = 'process exited'; break
    elapsed = time.monotonic() - start
finally:
    k.TerminateProcess(pi.hProcess, 0); k.WaitForSingleObject(pi.hProcess, 5000)
    time.sleep(0.5)
    for h in (pi.hThread, pi.hProcess, job): k.CloseHandle(h)
    u.CloseDesktop(desk)

def jsonl(path, rows): path.write_text(''.join(json.dumps(r) + '\n' for r in rows), encoding='utf-8')
jsonl(OUT / 'logs' / 'events.jsonl', events)
jsonl(OUT / 'logs' / 'frames.jsonl', frames)
left = running()
summary = {'stopped': why, 'seconds': round(elapsed, 2), 'frames': len(frames), 'events': len(events),
           'guards': guards, 'errors': errors[:5], 'processes_left': left}
(OUT / 'logs' / 'run.json').write_text(json.dumps(summary, indent=1))
print(json.dumps(summary))
sys.exit(0 if why == 'done' and not errors and left == 0 else 1)
