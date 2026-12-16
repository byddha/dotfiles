import assert from "node:assert/strict";
import { tmpdir } from "node:os";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
import { alias, importPkg } from "./pi-runtime.mjs";

const { arrangeStatus, automodeLine, createStatusline } = await importPkg("extensions/statusline.js");
const host = await import(pathToFileURL(alias["@earendil-works/pi-coding-agent"]));
const { mixColors, stripTerminalSequences, visibleWidth } = await import(pathToFileURL(alias["@earendil-works/pi-tui"]));
const { theme } = await import(new URL("./modes/interactive/theme/theme.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
host.initTheme("dark", false);

test("footer groups model and usage on the left and aligns mode on the right", () => {
  const width = 110;
  const mode = automodeLine({ enabled: true, denied: 2 }, theme, width);
  const { line, modeX } = arrangeStatus(width, theme, "Model", [
    { text: "medium" }, { text: "11.7k / 4%", tint: "accent" }, { text: "5h 98%", tint: "success" },
    { text: "7d 51%", tint: "success" }, { text: "main*" },
  ], mode);
  for (const [text, token] of [["11.7k / 4%", "accent"], ["5h 98%", "success"]]) {
    assert.ok(line.includes(theme.style(text, { fg: mixColors(theme.colors.muted, theme.colors[token], 0.4, "srgb") })));
  }
  const text = stripTerminalSequences(line);
  assert.match(text, /^Model · medium · 11.7k \/ 4% · 5h 98% · 7d 51% · main\*/);
  assert.equal(text.slice(modeX), "⏵⏵ Auto · guarded · 2 denied  Shift+Tab");
  assert.equal(visibleWidth(line), width);
  assert.ok(!line.includes("\x1b[48;"));
});

test("footer drops details cleanly at narrow terminal widths", () => {
  for (const width of [1, 4, 10, 20, 32, 52, 80]) {
    const mode = automodeLine({ enabled: false, denied: 7 }, theme, width);
    const { line, modeX } = arrangeStatus(width, theme, "模型 👋", ["high", "11.7k / 4%", "long-project-branch"].map(text => ({ text })), mode);
    assert.equal(visibleWidth(line), width);
    assert.equal(modeX + visibleWidth(mode), width);
    assert.doesNotMatch(stripTerminalSequences(line), /[\r\n]/);
    if (width >= 20) assert.match(stripTerminalSequences(line), /Unguarded|unguarded/);
  }
});

test("only clicks inside the right-hand mode group open denials", (t) => {
  const messages = [];
  const statuses = new Map([["pi-automode", "AM ● a:0 d:2"], ["other", "Other status"]]);
  const footer = createStatusline({ getThinkingLevel: () => "medium", sendUserMessage: (...args) => messages.push(args) }, {
    ui: { theme }, sessionManager: { getCwd: tmpdir, getSessionId: () => "test", getEntryCount: () => 0, getEntries: () => [] },
    getContextUsage: () => ({ tokens: 1000, percent: 5 }),
  }, { requestRender() {} }, theme, {
    onBranchChange: () => () => {}, getGitBranch: () => "main", getExtensionStatuses: () => statuses,
  });
  t.after(() => footer.dispose());
  const lines = footer.render(120).map(stripTerminalSequences);
  assert.equal(lines.length, 1);
  assert.match(lines[0], /API ~\$0.000 · main · Other status/);
  const start = lines[0].indexOf("⏵⏵");
  const event = { type: "click", button: "left", y: 0 };
  assert.equal(footer.handleMouse({ ...event, x: start - 1 }), undefined);
  assert.equal(footer.handleMouse({ ...event, x: start, y: 1 }), undefined);
  assert.equal(footer.handleMouse({ ...event, x: start }).handled, true);
  assert.deepEqual(messages, [["/automode denials", { expandPromptTemplates: true }]]);
  statuses.delete("pi-automode");
  assert.equal(footer.render(120).length, 1);
  assert.equal(footer.handleMouse({ ...event, x: start }), undefined);
});
