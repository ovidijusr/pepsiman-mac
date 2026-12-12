/**
 * Build-time HTML for index.html. Everything a crawler indexes (title, meta,
 * JSON-LD, the ReadMe text) is the same static markup visitors see; the
 * script only makes the windows draggable and starts Pepsiman.
 */
import type { SiteConfig } from "../config.ts";
import type { AssetManifest } from "./manifest.ts";

const esc = (s: string) =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** JSON inside <script> must never contain "</" or it can close the tag early. */
const jsonForScript = (v: unknown) => JSON.stringify(v, null, 2).replace(/<\//g, "<\\/");

export interface TemplateInput {
  config: SiteConfig;
  scriptUrl: string;
  /** Minified CSS, inlined so the first paint waits on no stylesheet request. */
  css: string;
  manifest: AssetManifest;
  hasOgImage: boolean;
}

export function jsonLd(config: SiteConfig) {
  const site = config.siteUrl;
  return {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "WebSite",
        "@id": `${site}/#website`,
        url: `${site}/`,
        name: config.siteName,
        alternateName: ["Pepsiman Desktop Mascot", "Pepsiman 1998", "Desktop Character: Pepsiman New Blue Model"],
        description: config.description,
        inLanguage: "en",
      },
      {
        "@type": "SoftwareSourceCode",
        "@id": `${site}/#source`,
        name: "pepsiman-mac",
        description:
          "Reverse-engineered rebuild of the 1998 Windows desktop toy Pepsiman New Blue Model: a WebAssembly engine for the browser and a native macOS app.",
        codeRepository: config.repoUrl,
        license: "https://opensource.org/licenses/MIT",
        programmingLanguage: ["Rust", "Swift", "TypeScript"],
        targetProduct: [{ "@id": `${site}/#web-app` }, { "@id": `${site}/#mac-app` }],
      },
      {
        "@type": "SoftwareApplication",
        "@id": `${site}/#web-app`,
        name: "Pepsiman New Blue Model (browser version)",
        url: `${site}/`,
        applicationCategory: "GameApplication",
        applicationSubCategory: "Desktop character",
        operatingSystem: "Any desktop or mobile browser with WebAssembly",
        browserRequirements: "Requires JavaScript and WebAssembly.",
        isAccessibleForFree: true,
        isBasedOn: { "@id": `${site}/#source` },
        offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
      },
      {
        "@type": "SoftwareApplication",
        "@id": `${site}/#mac-app`,
        name: "Pepsiman New Blue Model for macOS",
        applicationCategory: "GameApplication",
        applicationSubCategory: "Desktop character",
        operatingSystem: config.macRequirements.os,
        processorRequirements: config.macRequirements.cpu,
        downloadUrl: config.macDownloadUrl,
        isAccessibleForFree: true,
        isBasedOn: { "@id": `${site}/#source` },
        offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
      },
    ],
  };
}

const titleButtons = (opts: { min?: boolean; max?: boolean } = {}) => `
      <div class="titlebar-buttons">
        ${opts.min ? '<button type="button" class="tb-btn tb-min" data-action="minimize" aria-label="Minimize"></button>' : ""}
        ${opts.max ? '<button type="button" class="tb-btn tb-max" data-action="maximize" aria-label="Maximize"></button>' : ""}
        <button type="button" class="tb-btn tb-close" data-action="close" aria-label="Close"></button>
      </div>`;

export function renderIndexHtml({ config, scriptUrl, css, manifest, hasOgImage }: TemplateInput): string {
  const icon = manifest.icons; // data: URIs, so no <img> below makes a request
  const site = config.siteUrl;
  const canonical = `${site}/`;
  const ogImage = hasOgImage ? `${site}/${config.ogImagePath}` : null;
  const year = new Date().getFullYear();

  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <title>${esc(config.title)}</title>
  <meta name="description" content="${esc(config.description)}">
  <link rel="canonical" href="${canonical}">
  <meta name="robots" content="index, follow">
  <meta name="theme-color" content="#008080">
  <link rel="icon" href="assets/dc_pepsi.ico" sizes="32x32">

  <meta property="og:type" content="website">
  <meta property="og:site_name" content="${esc(config.siteName)}">
  <meta property="og:title" content="${esc(config.title)}">
  <meta property="og:description" content="${esc(config.description)}">
  <meta property="og:url" content="${canonical}">
  <meta property="og:locale" content="en_US">${ogImage ? `
  <meta property="og:image" content="${ogImage}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">` : ""}
  <meta name="twitter:card" content="${ogImage ? "summary_large_image" : "summary"}">
  <meta name="twitter:title" content="${esc(config.title)}">
  <meta name="twitter:description" content="${esc(config.description)}">${ogImage ? `
  <meta name="twitter:image" content="${ogImage}">` : ""}

  <script type="application/ld+json">
${jsonForScript(jsonLd(config))}
  </script>

${manifest.wasm ? `  <link rel="preload" href="${manifest.wasm.url}" as="fetch" type="application/wasm" crossorigin>\n  <link rel="preload" href="${manifest.pack.url}" as="fetch" crossorigin>\n` : ""}  <style>${css}</style>
  <script type="module" src="${scriptUrl}"></script>
</head>
<body>
  <div id="desktop" class="desktop">
    <nav class="desktop-icons" aria-label="Desktop icons">
      <button type="button" class="desktop-icon" data-open="pepsiman">
        <img src="${icon.dcPepsi}" width="32" height="32" alt="">
        <span>Pepsiman</span>
      </button>
      <button type="button" class="desktop-icon" data-open="readme">
        <img src="${icon.textFile}" width="32" height="32" alt="">
        <span>ReadMe.txt</span>
      </button>
      <a class="desktop-icon" data-open="download" href="${esc(config.macDownloadUrl)}">
        <img src="${icon.floppy}" width="32" height="32" alt="">
        <span>Download for macOS</span>
      </a>
      <a class="desktop-icon" data-open="github" href="${esc(config.repoUrl)}" target="_blank" rel="noopener">
        <img src="${icon.shortcutFolder}" width="32" height="32" alt="">
        <span>GitHub Source</span>
      </a>
    </nav>

    <div id="pepsi-layer" class="pepsi-layer" aria-hidden="true"></div>

    <section class="window notepad-window" id="win-readme" aria-labelledby="win-readme-title"
      data-window="readme" data-task-icon="${icon.textFile}" data-maximizable>
      <header class="titlebar">
        <img class="titlebar-icon" src="${icon.textFile}" width="16" height="16" alt="">
        <span class="titlebar-text" id="win-readme-title">ReadMe.txt - Notepad</span>${titleButtons({ min: true, max: true })}
      </header>
      <div class="menubar" role="menubar">
        <button type="button" class="menubar-item" data-menu="file"><u>F</u>ile</button>
        <button type="button" class="menubar-item" data-menu="help"><u>H</u>elp</button>
      </div>
      <div class="window-body notepad-body sunken">
        <main class="readme" id="readme">
          <h1>Pepsiman New Blue Model (1998), running in your browser</h1>

          <p>"Desktop Character: Pepsiman New Blue Model" is a small Japanese Windows 95 program made by Orsen in 1998.
          It puts a 3D Pepsiman on your desktop. He chases the mouse pointer while you play with him, wanders off on his
          own while you work, and does tricks when you ask. This page runs a rebuilt copy of that program, using the
          original model, motion and sound files.</p>

          <h2>How to play</h2>
          <ul>
            <li>Click Pepsiman to make him active. He runs after your pointer and listens to the keyboard.</li>
            <li>Click any window or the empty desktop and he goes inactive: he drops behind the windows and wanders.</li>
            <li>Drag him with the mouse (or your finger) to put him somewhere else.</li>
            <li>Keys while he is active: <kbd>S</kbd> Shuwaa! pose, <kbd>T</kbd> backflip, <kbd>B</kbd> snowboard,
            <kbd>H</kbd> <kbd>K</kbd> <kbd>W</kbd> training, <kbd>M</kbd> <kbd>V</kbd> vending machine,
            <kbd>C</kbd> turn into a can, <kbd>Ctrl</kbd>+<kbd>L</kbd> largest size, <kbd>Ctrl</kbd>+<kbd>S</kbd> smallest size.</li>
            <li>The 12-button palette does the same with the original 1998 button bitmaps. Right-click the tray icon
            next to the clock for every trick and all five sizes.</li>
          </ul>

          <h2>How it was rebuilt</h2>
          <p>The original is a 1998 MFC application with its own software renderer. Its file formats (the
          <code>.bac</code> skeleton, the <code>.mot</code> motion graph, the <code>.TRA</code> animation clips and the
          <code>.tbd</code> settings) and its behaviour were reverse-engineered from the executable, then the engine was
          written again from that specification. There are two ports: the engine on this page, compiled to WebAssembly,
          and a native macOS app. Both are tested against 300 frames captured from the original <code>.exe</code> and
          match all 300 with zero pixels different.</p>

          <h2>Pepsiman on your Mac</h2>
          <p>The macOS version runs from the menu bar, with the same tray menu and button palette. It needs
          ${esc(config.macRequirements.os)} on Apple Silicon, asks for no permissions, and stays under 1% CPU.</p>
          <p><a href="${esc(config.macDownloadUrl)}">${esc(config.macDirectDmgLabel)}</a></p>

          <h2>Source code</h2>
          <p>The reverse-engineering notes, the WebAssembly engine, the macOS app and this page are on GitHub:
          <a href="${esc(config.repoUrl)}">${esc(config.repoUrl.replace(/^https:\/\//, ""))}</a>. There is also a short
          <a href="https://ovi.lt/log/pepsiman-1998-desktop-toy/">write-up on ovi.lt</a>.</p>

          <h2>Credits</h2>
          <p>Pepsiman and Pepsi are trademarks of PepsiCo. The original program is by Orsen. This is a
          non-commercial preservation project with no connection to PepsiCo or Orsen. &copy; ${year}.</p>
        </main>
      </div>
    </section>

    <section class="window dialog" id="win-download" role="dialog" aria-labelledby="win-download-title"
      data-window="download" data-task-icon="${icon.floppy}" hidden>
      <header class="titlebar">
        <span class="titlebar-text" id="win-download-title">Download for macOS</span>${titleButtons()}
      </header>
      <div class="window-body dialog-body">
        <div class="dialog-row">
          <img src="${icon.floppy}" width="32" height="32" alt="">
          <div>
            <p><strong>Pepsiman New Blue Model for macOS</strong></p>
            <p>A native menu-bar app, written from the same reverse-engineered specification as this page.</p>
            <ul class="spec-list">
              <li>${esc(config.macRequirements.os)}</li>
              <li>${esc(config.macRequirements.cpu)}</li>
              <li>No permissions needed</li>
              <li>Under 1% CPU while running</li>
            </ul>
          </div>
        </div>
        <div class="dialog-buttons">
          <a class="btn default" href="${esc(config.macDownloadUrl)}" rel="noopener">${esc(config.macDirectDmgLabel)}</a>
          <a class="btn" href="${esc(config.repoUrl)}" target="_blank" rel="noopener">Source on GitHub</a>
          <button type="button" class="btn" data-action="close">Close</button>
        </div>
      </div>
    </section>

    <section class="window dialog" id="win-about" role="dialog" aria-labelledby="win-about-title"
      data-window="about" data-task-icon="${icon.dcPepsi}" hidden>
      <header class="titlebar">
        <span class="titlebar-text" id="win-about-title">About Pepsiman New Blue Model</span>${titleButtons()}
      </header>
      <div class="window-body dialog-body">
        <div class="dialog-row">
          <img src="${icon.bluePepsi}" width="32" height="32" alt="">
          <div>
            <p><strong>Desktop Character: Pepsiman New Blue Model</strong></p>
            <p>Original Windows program &copy; 1998 Orsen.<br>Browser and macOS ports rebuilt from the original data files.</p>
            <p>Pepsiman is a trademark of PepsiCo. Not affiliated with PepsiCo or Orsen.</p>
          </div>
        </div>
        <div class="dialog-buttons">
          <button type="button" class="btn default" data-action="close">OK</button>
        </div>
      </div>
    </section>

    <section class="window dialog" id="win-status" role="alertdialog" aria-labelledby="win-status-title"
      aria-describedby="status-text" data-window="status" hidden>
      <header class="titlebar">
        <span class="titlebar-text" id="win-status-title">Pepsiman New Blue Model</span>${titleButtons()}
      </header>
      <div class="window-body dialog-body">
        <div class="dialog-row">
          <img id="status-icon" src="${icon.dcPepsi}" width="32" height="32" alt="">
          <div>
            <p id="status-text">Loading Pepsiman…</p>
            <div class="progress sunken" id="status-progress" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0">
              <div class="progress-fill"></div>
            </div>
          </div>
        </div>
        <div class="dialog-buttons" id="status-buttons" hidden>
          <button type="button" class="btn default" data-action="close">OK</button>
        </div>
      </div>
    </section>

    <section class="window palette" id="win-palette" aria-labelledby="win-palette-title" data-window="palette" data-tool hidden>
      <header class="titlebar tool">
        <span class="titlebar-text" id="win-palette-title">Pepsiman New Blue Model</span>${titleButtons()}
      </header>
      <div class="palette-grid" id="palette-grid"></div>
      <div class="palette-status sunken" id="palette-status">Click a trick or drag Pepsiman</div>
    </section>
  </div>

  <footer class="taskbar" id="taskbar">
    <button type="button" class="start-button" id="start-button" aria-haspopup="menu" aria-expanded="false">
      <img src="${icon.dcPepsi}" width="16" height="16" alt=""><span>Start</span>
    </button>
    <div class="task-buttons" id="task-buttons"></div>
    <div class="tray sunken" id="tray">
      <button type="button" class="tray-icon" id="tray-icon" hidden aria-label="Pepsiman New Blue Model">
        <img src="${icon.inactive}" width="16" height="16" alt="">
      </button>
      <button type="button" class="tray-sound" id="tray-sound" aria-label="Toggle sound" title="Mute sound">
        <svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true"><path d="M2 6h3l4-3v10L5 10H2z" fill="currentColor"/><path class="sound-waves" d="M11 5.5a3.5 3.5 0 0 1 0 5M12.8 3.8a6 6 0 0 1 0 8.4" fill="none" stroke="currentColor" stroke-width="1.3"/><path class="sound-mute" d="M10.5 5.5l4 5m0-5l-4 5" fill="none" stroke="#c00" stroke-width="1.5"/></svg>
      </button>
      <span class="clock" id="clock"></span>
    </div>
  </footer>

  <div class="tooltip" id="tooltip" role="tooltip" hidden></div>

  <script type="application/json" id="pepsi-manifest">${jsonForScript(manifest)}</script>
</body>
</html>
`;
}
