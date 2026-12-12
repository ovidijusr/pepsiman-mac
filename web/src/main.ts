/**
 * Desktop wiring: icons, windows, Start menu, tray, palette, keyboard, and
 * the Active/Inactive rule from specs/behavior.md §7.2: Pepsiman is Active
 * while he (or his palette, or the tray icon) was the last thing clicked,
 * and Inactive as soon as any other window or the bare desktop is clicked.
 */
import { config } from "../config.ts";
import { SoundBank } from "./audio.ts";
import { readInlineManifest } from "./manifest.ts";
import { closeMenus, showMenu, type MenuEntry } from "./menu.ts";
import { Palette, type PaletteAction } from "./palette.ts";
import {
  EngineMissingError, loadAssets, PepsiRuntime, TRICK_KEYS, type LoadedAssets, type TrickKey,
} from "./pepsi-runtime.ts";
import { WindowManager, type Win } from "./wm.ts";

const $ = <T extends HTMLElement = HTMLElement>(sel: string) => document.querySelector<T>(sel)!;

// ---- preferences (the original kept these in c:\windows\dc_pepsi(blue).ini) ----------------

const prefs = {
  get(key: string, fallback: string): string {
    try { return localStorage.getItem(`pepsiman.${key}`) ?? fallback; } catch { return fallback; }
  },
  set(key: string, value: string): void {
    try { localStorage.setItem(`pepsiman.${key}`, value); } catch { /* private mode */ }
  },
};

const TRICKS: { key: TrickKey; label: string }[] = [
  { key: "s", label: "&Shuwaa! pose" },
  { key: "t", label: "Back&flip" },
  { key: "b", label: "Snow&board" },
  { key: "h", label: "Training 1" },
  { key: "k", label: "Training 2" },
  { key: "w", label: "Training 3" },
  { key: "m", label: "Vending machine 1" },
  { key: "v", label: "Vending machine 2" },
  { key: "c", label: "Turn into a &can" },
];

const SIZES: { step: number; label: string; shortcut?: string }[] = [
  { step: 5, label: "Largest (2.5×)", shortcut: "Ctrl+L" },
  { step: 4, label: "Large (2.2×)" },
  { step: 3, label: "Medium (2.0×)" },
  { step: 2, label: "Small (1.8×)" },
  { step: 1, label: "Smallest (1.4×)", shortcut: "Ctrl+S" },
];

// ---- elements --------------------------------------------------------------------------------

const desktop = $("#desktop");
const layer = $("#pepsi-layer");
const trayIcon = $<HTMLButtonElement>("#tray-icon");
const trayImg = trayIcon.querySelector("img")!;
const traySound = $<HTMLButtonElement>("#tray-sound");
const paletteStatus = $("#palette-status");
const startButton = $<HTMLButtonElement>("#start-button");
const manifest = readInlineManifest();

const sounds = new SoundBank(manifest.audio);
sounds.setMuted(prefs.get("muted", "false") === "true");
function syncSoundButton(): void {
  traySound.classList.toggle("muted", sounds.muted);
  traySound.setAttribute("aria-pressed", String(sounds.muted));
  traySound.title = sounds.muted ? "Turn sound on" : "Mute sound";
}
syncSoundButton();
traySound.addEventListener("click", toggleMute);

// Default 2.5× on desktop as in the original; phones start at 2.0× so he is large and easy to tap.
let sizeStep = Number(prefs.get("sizeStep", window.innerWidth < 700 ? "3" : "5")) || 5;
let assets: LoadedAssets | null = null;
let loadFailure: string | null = null;
let loading: Promise<void> | null = null;
let introPlayed = false;

// ---- window placement ------------------------------------------------------------------------

const PALETTE_W = 6 * 32 + 6;
const PALETTE_H = 2 * 32 + 6 + 18 + 18;
const isNarrow = (w: number) => w < 700;

const wm = new WindowManager(desktop, $("#task-buttons"), {
  place(win, { w, h }) {
    switch (win.name) {
      case "readme": {
        if (isNarrow(w)) return { left: 4, top: 4, width: w - 8, height: Math.max(200, h - PALETTE_H - 20) };
        const width = Math.min(580, w - 150);
        return { left: Math.max(110, w - width - 28), top: 20, width, height: Math.min(520, h - 48) };
      }
      case "palette":
        return isNarrow(w) ? { left: 4, top: h - PALETTE_H - 6 } : { left: 104, top: 14 };
      case "status":
        return { left: -1, top: Math.max(8, h - 190), width: Math.min(340, w - 16) };
      default:
        return { left: -1, top: -1, width: Math.min(400, w - 16) };
    }
  },
  onFocus(win) {
    closeMenus();
    runtime.setActive(win.name === "palette" && runtime.running);
  },
  onClose(win) {
    // WM_CLOSE on the dialog writes MenuDialog=FALSE; hiding from the menu does not (§10.1).
    if (win.name === "palette") prefs.set("menuDialog", "false");
  },
});

// ---- Pepsiman --------------------------------------------------------------------------------

const palette = new Palette($("#palette-grid"), manifest.paletteSheet, (a: PaletteAction, tip: string) => {
  paletteStatus.textContent = tip;
  if (a.kind === "trick") runtime.trick(a.key);
  else if (a.kind === "size") runtime.requestSize(a.step);
  else quitPepsiman();
});
palette.setSizeStep(sizeStep);

const runtime = new PepsiRuntime(layer, sounds, {
  onSizeStep(step) {
    sizeStep = step;
    prefs.set("sizeStep", String(step));
    palette.setSizeStep(step);
  },
  onActiveChange(active) {
    trayImg.src = active ? manifest.icons.active : manifest.icons.inactive;
    trayIcon.setAttribute("aria-label", `Pepsiman New Blue Model (${active ? "active" : "inactive"})`);
  },
});

function setStatus(opts: { text: string; progress?: number; error?: boolean }): void {
  const win = wm.get("status")!;
  $("#status-text").textContent = opts.text;
  const bar = $("#status-progress");
  bar.hidden = opts.progress === undefined;
  if (opts.progress !== undefined) {
    const pct = Math.round(opts.progress * 100);
    bar.setAttribute("aria-valuenow", String(pct));
    (bar.firstElementChild as HTMLElement).style.width = `${pct}%`;
  }
  $("#status-buttons").hidden = !opts.error;
  $<HTMLImageElement>("#status-icon").src = opts.error ? manifest.icons.warning : manifest.icons.dcPepsi;
  win.el.classList.toggle("error", !!opts.error);
}

function showLoadError(): void {
  setStatus({ text: loadFailure ?? "Pepsiman could not start.", error: true });
  wm.open("status");
}

async function launchPepsiman(): Promise<void> {
  if (runtime.running) {
    wakePepsiman();
    return;
  }
  if (loadFailure) { showLoadError(); return; }
  if (loading) return loading;

  loading = (async () => {
    try {
      if (!assets) {
        setStatus({ text: "Loading Pepsiman New Blue Model…", progress: 0 });
        wm.open("status", { focus: false });
        assets = await loadAssets(manifest, (f, label) =>
          setStatus({ text: `Loading ${label}…`, progress: f }));
      }
      await runtime.start(assets, sizeStep, homePoint());
      wm.hide("status");
      trayIcon.hidden = false;
      if (prefs.get("menuDialog", "true") === "true") wm.open("palette", { focus: false });
      wakePepsiman(); // the 1998 app starts Active: its frame takes focus at launch
      if (!introPlayed) {
        introPlayed = true;
        runtime.trick("s"); // Shuwaa! pose on arrival so he immediately does something
      }
    } catch (err) {
      console.error("[pepsiman]", err);
      loadFailure = err instanceof EngineMissingError
        ? "The Pepsiman engine (pepsi_wasm.wasm) isn't available yet, so he can't run on this page right now. " +
          "Everything else here works, and the macOS app is on GitHub."
        : `Pepsiman could not start: ${err instanceof Error ? err.message : String(err)}`;
      showLoadError();
    } finally {
      loading = null;
    }
  })();
  return loading;
}

/** Where he runs before the pointer has been seen: open desktop, clear of the ReadMe. */
function homePoint(): { x: number; y: number } {
  const w = desktop.clientWidth, h = desktop.clientHeight;
  if (isNarrow(w)) return { x: Math.round(w * 0.55), y: Math.round(h * 0.62) };
  const readme = wm.get("readme")!.el;
  const open = !readme.hidden && !readme.classList.contains("minimized");
  const right = open ? readme.offsetLeft : w;
  return { x: Math.round((110 + right) / 2), y: Math.round(h * 0.65) };
}

/** Make him Active, the way clicking him or the tray icon does. */
function wakePepsiman(): void {
  if (!runtime.running) return;
  wm.blurAll();
  runtime.setActive(true);
}

function quitPepsiman(): void {
  runtime.quit();
  trayIcon.hidden = true;
  closeMenus();
  wm.hide("palette");
}

function togglePalette(): void {
  if (wm.isOpen("palette")) wm.hide("palette");
  else { wm.open("palette"); prefs.set("menuDialog", "true"); }
}

function toggleMute(): void {
  sounds.setMuted(!sounds.muted);
  prefs.set("muted", String(sounds.muted));
  syncSoundButton();
}

// ---- pointer routing: Pepsiman hit test, Active/Inactive ---------------------------------------

document.addEventListener("pointerdown", (e) => {
  const t = e.target as Element;
  if (t.closest(".taskbar, .menu")) return;
  const inWindow = t.closest(".window");

  // Opaque pixel under the pointer? Active Pepsiman sits above every window;
  // Inactive he is behind them, so only the desktop and icons can reveal him.
  if (e.button === 0 && runtime.running && (runtime.active || !inWindow) && runtime.hitTest(e.clientX, e.clientY)) {
    e.preventDefault();
    e.stopPropagation();
    closeMenus();
    wakePepsiman();
    runtime.beginDrag(e);
    return;
  }
  if (!inWindow) {
    // Bare desktop or an icon: everything loses focus, including Pepsiman.
    closeMenus();
    wm.blurAll();
    runtime.setActive(false);
  }
}, { capture: true });

// ---- keyboard: accelerators (§8.2), only while Active --------------------------------------------

window.addEventListener("keydown", (e) => {
  if (!runtime.running || !runtime.active || e.altKey) return;
  const key = e.key.toLowerCase();
  const ctrl = e.ctrlKey || e.metaKey;
  if (ctrl && !e.shiftKey) {
    if (key === "l") runtime.requestSize(5);
    else if (key === "s" || key === "m") runtime.requestSize(1);
    else if (key === "q") quitPepsiman();
    else return;
    e.preventDefault();
    return;
  }
  if (ctrl || e.key.length !== 1) return;
  if (!e.shiftKey && (TRICK_KEYS as readonly string[]).includes(e.key)) runtime.trick(e.key as TrickKey);
  else runtime.char(e.key); // WM_CHAR path: reaches Tricks with no motion mapping
  e.preventDefault();
});

// ---- desktop icons --------------------------------------------------------------------------------

function openIcon(name: string): void {
  switch (name) {
    case "pepsiman":
      void launchPepsiman().then(() => {
        if (runtime.running) { wm.open("palette", { focus: false }); prefs.set("menuDialog", "true"); wakePepsiman(); }
      });
      break;
    case "readme": wm.open("readme"); break;
    case "download": wm.open("download"); break;
    case "github": window.open(config.repoUrl, "_blank", "noopener"); break;
  }
}

for (const icon of document.querySelectorAll<HTMLElement>(".desktop-icon")) {
  const name = icon.dataset.open!;
  icon.addEventListener("click", (e) => {
    e.preventDefault();
    for (const other of document.querySelectorAll(".desktop-icon.selected")) other.classList.remove("selected");
    icon.classList.add("selected");
    openIcon(name);
  });
}

// ---- menus ------------------------------------------------------------------------------------------

const trickEntries = (): MenuEntry[] =>
  TRICKS.map((t) => ({ label: t.label, shortcut: t.key.toUpperCase(), disabled: !runtime.running, action: () => runtime.trick(t.key) }));

const sizeEntries = (): MenuEntry[] =>
  SIZES.map((s) => ({ label: s.label, shortcut: s.shortcut, checked: sizeStep === s.step, disabled: !runtime.running, action: () => runtime.requestSize(s.step) }));

/** Tray menu 129, in its original order (§10.3). */
function trayMenu(): MenuEntry[] {
  return [
    ...trickEntries(),
    "-",
    ...sizeEntries(),
    "-",
    { label: "Show/Hide &Menu Buttons", checked: wm.isOpen("palette"), action: togglePalette },
    { label: "M&ute Sound", checked: sounds.muted, action: toggleMute },
    "-",
    { label: "&About Pepsiman…", action: () => wm.open("about") },
    "-",
    { label: "&Close Pepsiman", shortcut: "Ctrl+Q", action: quitPepsiman },
  ];
}

function startMenu(): MenuEntry[] {
  return [
    { label: "&Pepsiman", icon: manifest.icons.dcPepsi, action: () => openIcon("pepsiman") },
    { label: "&Tricks", icon: manifest.icons.bluePepsi, submenu: trickEntries() },
    { label: "&Size", icon: manifest.icons.bluePepsi, submenu: sizeEntries() },
    "-",
    { label: "Show/Hide &Menu Palette", icon: manifest.icons.menuPalette, checked: wm.isOpen("palette"), disabled: !runtime.running, action: togglePalette },
    { label: sounds.muted ? "Turn Sound &On" : "M&ute Sound", icon: manifest.icons.active, action: toggleMute },
    "-",
    { label: "&ReadMe.txt", icon: manifest.icons.textFile, action: () => wm.open("readme") },
    { label: "&Download for macOS", icon: manifest.icons.floppy, action: () => wm.open("download") },
    { label: "&GitHub Source", icon: manifest.icons.shortcutFolder, action: () => openIcon("github") },
    "-",
    { label: "&About Pepsiman…", icon: manifest.icons.dcPepsi, action: () => wm.open("about") },
    { label: "Sh&ut Down Pepsiman…", icon: manifest.icons.menuQuit, disabled: !runtime.running, action: quitPepsiman },
  ];
}

startButton.dataset.menuOwner = "start-menu";
let startOpen = false;
startButton.addEventListener("click", () => {
  if (startOpen) { closeMenus(); return; }
  const r = startButton.getBoundingClientRect();
  startOpen = true;
  startButton.classList.add("pressed");
  startButton.setAttribute("aria-expanded", "true");
  showMenu(startMenu(), {
    x: r.left, y: r.top - 1, above: true, banner: "<b>Pepsiman</b>98", className: "start-menu",
    onClose: () => {
      startOpen = false;
      startButton.classList.remove("pressed");
      startButton.setAttribute("aria-expanded", "false");
    },
  });
});

// Tray (0040a6b0): left click activates; right click activates and opens menu 129.
// Touch has no right button, so a tap opens the menu too.
function openTrayMenu(): void {
  wakePepsiman();
  const r = trayIcon.getBoundingClientRect();
  showMenu(trayMenu(), { x: r.right, y: r.top - 1, above: true, alignRight: true, className: "tray-menu" });
}
let trayPointerType = "mouse";
trayIcon.dataset.menuOwner = "tray-menu";
trayIcon.addEventListener("pointerdown", (e) => { trayPointerType = e.pointerType; });
trayIcon.addEventListener("click", () => {
  if (trayPointerType === "touch") openTrayMenu();
  else wakePepsiman();
});
trayIcon.addEventListener("contextmenu", (e) => { e.preventDefault(); openTrayMenu(); });

// Notepad menu bar.
for (const item of document.querySelectorAll<HTMLElement>(".menubar-item")) {
  item.dataset.menuOwner = `menubar-${item.dataset.menu}`;
  item.addEventListener("click", () => {
    const r = item.getBoundingClientRect();
    const entries: MenuEntry[] = item.dataset.menu === "file"
      ? [{ label: "E&xit", action: () => wm.close("readme") }]
      : [
          { label: "&Download for macOS…", action: () => wm.open("download") },
          { label: "&View Source on GitHub", action: () => openIcon("github") },
          "-",
          { label: "&About Pepsiman…", action: () => wm.open("about") },
        ];
    item.classList.add("open");
    showMenu(entries, { x: r.left, y: r.bottom, className: `menubar-${item.dataset.menu}`, onClose: () => item.classList.remove("open") });
  });
}

// ---- tooltips (yellow, after a short hover, like TTN_NEEDTEXT) --------------------------------------

const tooltip = $("#tooltip");
let tipTimer = 0;
document.addEventListener("pointerover", (e) => {
  const el = (e.target as Element).closest<HTMLElement>("[data-tip]");
  clearTimeout(tipTimer);
  tooltip.hidden = true;
  if (!el || e.pointerType !== "mouse") return;
  tipTimer = window.setTimeout(() => {
    tooltip.textContent = el.dataset.tip!;
    tooltip.hidden = false;
    const r = el.getBoundingClientRect();
    const left = Math.min(r.left + 8, window.innerWidth - tooltip.offsetWidth - 2);
    tooltip.style.left = `${Math.max(2, left)}px`;
    tooltip.style.top = `${r.bottom + 4}px`;
  }, 450);
});
document.addEventListener("pointerdown", () => { clearTimeout(tipTimer); tooltip.hidden = true; }, true);

// ---- clock ----------------------------------------------------------------------------------------

const clock = $("#clock");
function tickClock(): void {
  const now = new Date();
  clock.textContent = now.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  clock.title = now.toLocaleDateString([], { weekday: "long", year: "numeric", month: "long", day: "numeric" });
  setTimeout(tickClock, 60_000 - (now.getSeconds() * 1000 + now.getMilliseconds()) + 50);
}
tickClock();

// ---- boot ---------------------------------------------------------------------------------------

wm.placeInitial();
const readmeWin = wm.get("readme");
if (readmeWin) wm.minimize(readmeWin);
void launchPepsiman();

declare global { interface Window { pepsiman?: unknown } }
window.pepsiman = { runtime, wm, sounds }; // handy from the console
