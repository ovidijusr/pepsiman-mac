/**
 * Win95 popup menus (Start menu, tray menu, Notepad menu bar), with check
 * marks, separators, cascading submenus and arrow-key navigation.
 * "&" in a label marks the underlined access key, as in Win32 resources.
 */

export type MenuEntry =
  | "-"
  | {
      label: string;
      shortcut?: string;
      checked?: boolean;
      disabled?: boolean;
      icon?: string;
      action?: () => void;
      submenu?: MenuEntry[];
    };

export interface MenuOptions {
  /** Viewport point the menu hangs from. */
  x: number;
  y: number;
  /** Grow upward from y (Start/tray menus sit above the taskbar). */
  above?: boolean;
  /** Right-align to x (tray menu, like TPM_RIGHTALIGN). */
  alignRight?: boolean;
  /** Start-menu banner text down the left edge. */
  banner?: string;
  className?: string;
  onClose?: () => void;
}

let openRoot: { el: HTMLElement; close: () => void } | null = null;

export function closeMenus(): void {
  openRoot?.close();
}

export function isMenuOpen(): boolean {
  return openRoot !== null;
}

function renderLabel(label: string): DocumentFragment {
  const frag = document.createDocumentFragment();
  const i = label.indexOf("&");
  if (i < 0 || i === label.length - 1) {
    frag.append(label.replace("&", ""));
    return frag;
  }
  frag.append(label.slice(0, i));
  const u = document.createElement("u");
  u.textContent = label[i + 1]!;
  frag.append(u, label.slice(i + 2));
  return frag;
}

function build(entries: MenuEntry[], opts: MenuOptions, root: () => void, depth: number): HTMLElement {
  const menu = document.createElement("div");
  menu.className = `menu raised${opts.className ? ` ${opts.className}` : ""}`;
  menu.setAttribute("role", "menu");
  menu.tabIndex = -1;

  let list: HTMLElement = menu;
  if (opts.banner && depth === 0) {
    menu.classList.add("has-banner");
    const banner = document.createElement("div");
    banner.className = "menu-banner";
    banner.setAttribute("aria-hidden", "true");
    banner.innerHTML = `<span>${opts.banner}</span>`;
    list = document.createElement("div");
    list.className = "menu-list";
    menu.append(banner, list);
  }

  let openChild: HTMLElement | null = null;
  const closeChild = () => { openChild?.remove(); openChild = null; };
  const items: HTMLElement[] = [];

  for (const entry of entries) {
    if (entry === "-") {
      const sep = document.createElement("div");
      sep.className = "menu-sep";
      sep.setAttribute("role", "separator");
      list.appendChild(sep);
      continue;
    }
    const item = document.createElement("div");
    item.className = "menu-item";
    item.setAttribute("role", entry.checked !== undefined ? "menuitemcheckbox" : "menuitem");
    if (entry.checked !== undefined) item.setAttribute("aria-checked", String(entry.checked));
    if (entry.disabled) { item.classList.add("disabled"); item.setAttribute("aria-disabled", "true"); }
    if (entry.submenu) item.setAttribute("aria-haspopup", "menu");
    item.tabIndex = -1;

    const gutter = document.createElement("span");
    gutter.className = "menu-gutter";
    if (entry.icon) {
      const img = document.createElement("img");
      img.src = entry.icon; img.alt = ""; img.width = depth === 0 && opts.banner ? 24 : 16; img.height = img.width;
      gutter.appendChild(img);
    } else if (entry.checked) {
      gutter.classList.add("checked");
    }
    const label = document.createElement("span");
    label.className = "menu-label";
    label.appendChild(renderLabel(entry.label));
    const right = document.createElement("span");
    right.className = entry.submenu ? "menu-arrow" : "menu-shortcut";
    if (entry.shortcut) right.textContent = entry.shortcut;
    item.append(gutter, label, right);

    const openSub = () => {
      if (!entry.submenu || entry.disabled) return;
      closeChild();
      const r = item.getBoundingClientRect();
      const child = build(entry.submenu, { x: r.right - 3, y: r.top - 3 }, root, depth + 1);
      document.body.appendChild(child);
      fit(child, r.right - 3, r.top - 3, false, false, r.left + 3);
      openChild = child;
      return child;
    };

    item.addEventListener("pointerenter", () => {
      for (const it of items) it.classList.toggle("hover", it === item);
      if (entry.submenu) openSub(); else closeChild();
    });
    item.addEventListener("click", (e) => {
      e.stopPropagation();
      if (entry.disabled) return;
      if (entry.submenu) { openSub(); return; }
      root();
      entry.action?.();
    });
    (item as HTMLElement & { _open?: () => HTMLElement | undefined })._open = openSub;
    items.push(item);
    list.appendChild(item);
  }

  menu.addEventListener("keydown", (e) => {
    const cur = items.findIndex((it) => it.classList.contains("hover"));
    const move = (d: number) => {
      const n = items.length;
      let i = cur;
      for (let k = 0; k < n; k++) {
        i = (i + d + n) % n;
        if (!items[i]!.classList.contains("disabled")) break;
      }
      for (const it of items) it.classList.toggle("hover", it === items[i]);
      closeChild();
    };
    if (e.key === "ArrowDown") { move(1); e.preventDefault(); }
    else if (e.key === "ArrowUp") { move(-1); e.preventDefault(); }
    else if ((e.key === "ArrowRight" || e.key === "Enter" || e.key === " ") && cur >= 0) {
      const it = items[cur] as HTMLElement & { _open?: () => HTMLElement | undefined };
      if (it.getAttribute("aria-haspopup")) {
        const child = it._open?.();
        child?.querySelector<HTMLElement>(".menu-item")?.classList.add("hover");
        child?.focus();
      } else if (e.key !== "ArrowRight") it.click();
      e.preventDefault();
    } else if (e.key === "ArrowLeft" && depth > 0) {
      menu.remove();
      e.preventDefault();
    } else if (e.key === "Escape") {
      root();
      e.preventDefault();
    }
    e.stopPropagation();
  });

  // Submenus are separate nodes in <body>; remember them so closing the root removes them.
  const origRemove = menu.remove.bind(menu);
  menu.remove = () => { closeChild(); origRemove(); };
  return menu;
}

/** Keep a menu inside the viewport, flipping sides like Windows does. */
function fit(el: HTMLElement, x: number, y: number, above: boolean, alignRight: boolean, flipX?: number): void {
  const vw = window.innerWidth, vh = window.innerHeight;
  const w = el.offsetWidth, h = el.offsetHeight;
  let left = alignRight ? x - w : x;
  if (left + w > vw) left = flipX !== undefined ? flipX - w : vw - w;
  left = Math.max(0, left);
  let top = above ? y - h : y;
  if (top + h > vh) top = Math.max(0, vh - h);
  if (top < 0) top = 0;
  el.style.left = `${left}px`;
  el.style.top = `${top}px`;
}

export function showMenu(entries: MenuEntry[], opts: MenuOptions): void {
  closeMenus();
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    el.remove();
    document.removeEventListener("pointerdown", outside, true);
    window.removeEventListener("blur", close);
    if (openRoot?.el === el) openRoot = null;
    opts.onClose?.();
  };
  const el = build(entries, opts, close, 0);
  document.body.appendChild(el);
  fit(el, opts.x, opts.y, !!opts.above, !!opts.alignRight);
  el.focus({ preventScroll: true });

  const outside = (e: PointerEvent) => {
    const t = e.target as Element;
    if (t.closest(".menu")) return;
    if (t.closest("[data-menu-owner]") && (t.closest("[data-menu-owner]") as HTMLElement).dataset.menuOwner === opts.className) return;
    close();
  };
  // Defer so the click that opened the menu doesn't close it.
  setTimeout(() => document.addEventListener("pointerdown", outside, true), 0);
  window.addEventListener("blur", close);
  openRoot = { el, close };
}
