// VizNutrition3 design tokens — single source of truth for the video.
// Mirrors the app's design language so the mockups read as the real product.

export const colors = {
  bg: "#0F0F14",
  bgDeep: "#08080C",
  card: "#1E1E28",
  cardHi: "#26263340",
  border: "#383844",
  green: "#2DF26B", // primary / LiDAR / protein-ish
  amber: "#FFBF1A", // calories
  blue: "#4DB3FF", // fat
  carb: "#B98BFF", // carbs (violet, complements the trio)
  text: "#F2F3F5",
  textDim: "#9A9AA8",
  textFaint: "#5A5A68",
} as const;

export const font =
  '"SF Pro Display", -apple-system, "Segoe UI", Helvetica, Arial, system-ui, sans-serif';

export const fontMono =
  '"SF Mono", ui-monospace, "Menlo", "Roboto Mono", monospace';

// Video config
export const FPS = 30;
export const WIDTH = 1080;
export const HEIGHT = 1920;

// Scene durations in seconds -> frames helper
export const sec = (s: number) => Math.round(s * FPS);

// Storyboard timing (seconds)
export const SCENES = {
  hook: 4,
  turn: 4,
  scan: 8,
  identify: 6,
  weigh: 6,
  results: 7,
  close: 3,
} as const;

export const TOTAL_SECONDS = Object.values(SCENES).reduce((a, b) => a + b, 0);
