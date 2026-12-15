import { replaceControlCharacters, truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";

const TOAST_MS = 2000;

export function createActionToast(tui, getTheme) {
  let overlay;
  let timer;
  let disposed = false;

  function hide() {
    clearTimeout(timer);
    timer = undefined;
    overlay?.hide();
    overlay = undefined;
  }

  return {
    show(text, tone, point) {
      if (disposed) return;
      hide();
      const label = " " + replaceControlCharacters(text) + " ";
      const width = Math.min(tui.terminal.columns, visibleWidth(label));
      const position = point ? {
        row: Math.max(0, Math.min(tui.terminal.rows - 1, point.y === 0 ? 1 : point.y - 1)),
        col: Math.max(0, Math.min(tui.terminal.columns - width, point.x - width)),
      } : { anchor: "bottom-right" };
      overlay = tui.showOverlay({
        render(availableWidth) {
          return [getTheme().style(truncateToWidth(label, availableWidth, "…", true), {
            fg: tone, bg: "selectedBg", bold: true,
          })];
        },
        invalidate() {},
      }, { ...position, width, nonCapturing: true });
      timer = setTimeout(hide, TOAST_MS);
    },
    dispose() {
      disposed = true;
      hide();
    },
  };
}
