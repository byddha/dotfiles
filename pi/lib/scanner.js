import { colorToRgb, mixColors, rgbColor } from "@earendil-works/pi-tui";
import { terminalBackground } from "./terminal.js";

// Knight Rider scanner ported from OpenCode (anomalyco/opencode, MIT),
// packages/tui/src/ui/spinner.ts: 8 cells, bidirectional, holds at both ends.
const WIDTH = 8;
const HOLD_START = 30;
const HOLD_END = 9;
const TRAIL_STEPS = 6;
const INACTIVE_ALPHA = 0.2;

export const SCANNER_FRAME_MS = 40;

function scannerState(frame) {
  if (frame < WIDTH) return { position: frame, forward: true, moved: frame, moveTotal: WIDTH };
  if (frame < WIDTH + HOLD_END) {
    return { position: WIDTH - 1, forward: true, held: frame - WIDTH, holdTotal: HOLD_END };
  }
  const back = frame - WIDTH - HOLD_END;
  if (back < WIDTH - 1) return { position: WIDTH - 2 - back, forward: false, moved: back, moveTotal: WIDTH - 1 };
  return { position: 0, forward: false, held: back - (WIDTH - 1), holdTotal: HOLD_START };
}

// The terminal has no alpha for text, so each alpha step is composited over
// the background here.
export function scannerFrames(theme) {
  const background = terminalBackground();
  const accent = colorToRgb(theme.colors.accent);
  const over = (alpha, brightness = 1) =>
    mixColors(background, rgbColor(...[accent.r, accent.g, accent.b].map((v) => Math.min(255, v * brightness))), alpha, "srgb");
  const trail = Array.from({ length: TRAIL_STEPS }, (_, i) => (i === 0 ? over(1) : i === 1 ? over(0.9, 1.15) : over(0.65 ** (i - 1))));
  const total = WIDTH + HOLD_END + (WIDTH - 1) + HOLD_START;
  return Array.from({ length: total }, (_, frame) => {
    const state = scannerState(frame);
    const holding = state.held !== undefined;
    const fade = holding ? 1 - Math.min(state.held / state.holdTotal, 1) : Math.min(state.moved / Math.max(1, state.moveTotal - 1), 1);
    const inactive = over(INACTIVE_ALPHA * fade);
    let out = "";
    for (let cell = 0; cell < WIDTH; cell++) {
      const distance = state.forward ? state.position - cell : cell - state.position;
      const index = holding ? distance + state.held : distance >= 0 ? distance : -1;
      out += index >= 0 && index < trail.length
        ? theme.style("■", { fg: trail[index] })
        : theme.style("⬝", { fg: inactive });
    }
    return out;
  });
}
