import { Theme } from "@earendil-works/pi-coding-agent";

// Pi does not expose the terminal background to extensions, but a theme token
// left as "" resolves to the background color the terminal reported.
export function terminalBackground() {
  return new Theme({ muted: "", text: "", thinkingXhigh: "" }, { selectedBg: "" }, "truecolor").colors.selectedBg;
}
