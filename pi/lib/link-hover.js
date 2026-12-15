import {
  TuiAltScreen, getOsc8LinkAtColumn, replaceControlCharacters,
  truncateToWidth, visibleWidth,
} from "@earendil-works/pi-tui";
import { patch } from "./prototype-patch.js";

// Pi 1.5 exposes OSC 8 hit-testing, but not a hover event. Keep the small
// renderer-specific adapter here; native mouse dispatch/click handling is unchanged.
export function installLinkHover(tui, getTheme, pointerSupported, pointer) {
  let disposed = false;
  let point;
  let destination;
  let preview;
  let pointerOwner;
  let previewBottom;

  function resetPreview() {
    preview?.hide();
    preview = undefined;
    destination = undefined;
  }

  function reset() {
    resetPreview();
    if (pointerOwner) pointerOwner.terminal.write("\x1b]22;default\x1b\\");
    pointerOwner = undefined;
    pointer.point = undefined;
  }

  function update(renderer) {
    const url = point && getOsc8LinkAtColumn(renderer.previousScreen[point.y] ?? "", point.x);
    const hovered = url || (point && pointer.point?.x === point.x && pointer.point.y === point.y
      && pointer.line === renderer.previousScreen[point.y]);
    if (pointerSupported && hovered && pointerOwner !== renderer) {
      if (pointerOwner) pointerOwner.terminal.write("\x1b]22;default\x1b\\");
      renderer.terminal.write("\x1b]22;pointer\x1b\\");
      pointerOwner = renderer;
    } else if (!hovered && pointerOwner) {
      pointerOwner.terminal.write("\x1b]22;default\x1b\\");
      pointerOwner = undefined;
    }
    const bottom = point?.y !== renderer.terminal.rows - 1;
    if (url === destination && (!url || bottom === previewBottom)) return;
    resetPreview();
    if (!url) return;
    destination = url;
    previewBottom = bottom;
    const label = "↗ " + replaceControlCharacters(url);
    preview = renderer.showOverlay({
      render(width) {
        const text = truncateToWidth(" " + label + " ", width, "…", true);
        const theme = getTheme();
        return [theme.bg("selectedBg", theme.fg("text", text))];
      },
      invalidate() {},
    }, {
      anchor: bottom ? "bottom-right" : "top-right",
      width: Math.min(renderer.terminal.columns, visibleWidth(label) + 2),
      nonCapturing: true,
    });
  }

  const guarded = (run) => (original) => function (...args) {
    if (disposed || this.children !== tui.children) return original.apply(this, args);
    return run.call(this, original, args);
  };
  const restore = patch("link-hover", TuiAltScreen.prototype, { replace: {
    handleMouseEvent: guarded(function (original, args) {
      pointer.point = undefined;
      const [event] = args;
      point = !event.release && (event.button & 32) !== 0 && (event.button & 3) === 3
        ? { x: event.x, y: event.y } : undefined;
      const result = original.apply(this, args);
      pointer.line = pointer.point && this.previousScreen[pointer.point.y];
      update(this);
      return result;
    }),
    handleViewportInput: guarded(function (original, args) {
      if (!args[0].startsWith("\x1b[<")) {
        point = undefined;
        reset();
      }
      return original.apply(this, args);
    }),
    doRender: guarded(function (original, args) {
      const result = original.apply(this, args);
      if (!this.stopped) update(this);
      return result;
    }),
    beforeTerminalStop: guarded(function (original, args) {
      point = undefined;
      reset();
      return original.apply(this, args);
    }),
  } });

  return () => {
    disposed = true;
    point = undefined;
    reset();
    restore();
  };
}
