/**
 * Site-wide settings. Edit here before deploying; build.ts, index.html,
 * robots.txt, sitemap.xml and the in-page links all read from this file.
 */
export const config = {
  /** Public origin, no trailing slash. Placeholder until the final domain is confirmed. */
  siteUrl: "https://pepsiman.ovi.lt",
  repoUrl: "https://github.com/ovidijusr/pepsiman-mac",
  macDownloadUrl: "https://github.com/ovidijusr/pepsiman-mac/releases/latest",
  macDirectDmgLabel: "Download for macOS (Apple Silicon)",

  siteName: "Pepsiman New Blue Model",
  title: "Pepsiman (1998) in the Browser — Win95 Desktop & macOS Port",
  description:
    "Pepsiman New Blue Model, the 1998 Windows desktop toy, rebuilt in WebAssembly on a Win95-style desktop. Play it here or get the native macOS app.",
  /** Optional 1200×630 social preview. Drop a file at web/public/og.png and it is picked up. */
  ogImagePath: "og.png",
  macRequirements: {
    os: "macOS 14 or later",
    cpu: "Apple Silicon (M1 or newer)",
  },
} as const;

export type SiteConfig = typeof config;

/**
 * Files whose names carry a content hash and may be cached forever:
 * Bun's name-<8 chars>.js and build.ts's name.<10 hex>.bin/.wasm/.png. (.css and .mp3 stay in the
 * pattern for the files older builds left on the server, which cached pages may still ask for.)
 * server.ts uses this; web/deploy/Caddyfile repeats it, so keep the two in step.
 */
export const IMMUTABLE_ASSET = /(-[a-z0-9]{8}\.(js|css)|\.[0-9a-f]{10}\.(bin|wasm|png|mp3))$/;
