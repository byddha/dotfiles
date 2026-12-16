import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { after, before, test } from "node:test";
import { alias, importPkg } from "./pi-runtime.mjs";

const extension = await importPkg("extensions/compact-tools.js");
const { createCodeHighlighter } = await importPkg("lib/shiki.js");
const { installTranscript } = await importPkg("lib/transcript.js");
const { installCodePanels } = await importPkg("lib/code-panels.js");
const host = await import(pathToFileURL(alias["@earendil-works/pi-coding-agent"]));
const { Container, Text, getCapabilities, setCapabilities, stripTerminalSequences, visibleWidth } = await import(pathToFileURL(alias["@earendil-works/pi-tui"]));
const { theme, getThemeByName, setThemeInstance } = await import(new URL("./modes/interactive/theme/theme.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
host.initTheme("dark", false);
let highlighter;
before(async () => { highlighter = await createCodeHighlighter(); });
after(() => highlighter?.dispose());

const factories = {
  bash: host.createBashToolDefinition,
  powershell: host.createPowerShellToolDefinition,
  read: host.createReadToolDefinition,
  edit: host.createEditToolDefinition,
  write: host.createWriteToolDefinition,
  ls: host.createLsToolDefinition,
  find: host.createFindToolDefinition,
  grep: host.createGrepToolDefinition,
};
let sequence = 0;

function fixture(t) {
  const clock = extension.createToolClock();
  clock.enable();
  const dispose = extension.installCompactSpacing();
  let renders = 0;
  const ui = { requestRender() { renders++; } };
  const opened = [];
  const hovered = [];
  const actions = { open: (target, point) => opened.push({ target, point }), hover: (point) => hovered.push(point) };
  t.after(() => { clock.dispose(); dispose(); });
  return {
    clock,
    ui,
    actions,
    opened,
    hovered,
    get renders() { return renders; },
    tool(name, args) {
      const native = factories[name]("/tmp");
      const renderer = extension.createCompactRenderers(name, native, clock, highlighter, actions);
      assert.equal(renderer.execute, native.execute);
      const component = new host.ToolExecutionComponent(name, `tool-${++sequence}`, args, { showImages: false }, renderer, ui, "/tmp");
      component.setArgsComplete();
      return component;
    },
  };
}

function plain(component, width = 100) {
  return component.render(width).map(stripTerminalSequences);
}

function result(text, details, durationMs = 450) {
  return { content: [{ type: "text", text }], details, durationMs };
}

function click(component, y = 0) {
  return component.handleMouse({ type: "click", button: "left", x: 5, y, screenX: 5, screenY: y, width: 100, height: component.render(100).length });
}

test("single-line tools use text labels, status, and expansion markers", (t) => {
  const f = fixture(t);
  for (const [name, args, output, label] of [
    ["read", { path: "/tmp/example.json", offset: 2, limit: 3 }, '{"hello": true}', "Read /tmp/example.json · 2–4"],
    ["write", { path: "/tmp/example.json", content: "a\nb" }, "Written", "Write /tmp/example.json"],
    ["ls", { path: "/tmp" }, "a.js\nb.js", "List /tmp"],
    ["find", { pattern: "*.js", path: "/tmp" }, "a.js", 'Find "*.js" · /tmp'],
    ["grep", { pattern: "hello", path: "/tmp" }, "a.js:1: hello", 'Grep "hello" · /tmp'],
  ]) {
    const component = f.tool(name, args);
    component.updateResult(result(output));
    const lines = component.render(100);
    assert.equal(lines.length, 1, name);
    assert.ok(stripTerminalSequences(lines[0]).includes(`▸ ✓ ${label}`), name);
    assert.ok(lines[0].includes("\x1b[48;"), name);
    assert.match(lines[0], /\x1b\[(?:\d+;)*1(?:;\d+)*m/, name);
    if (name === "read") assert.ok(!stripTerminalSequences(lines[0]).includes(output));
  }
});

test("tool runs bridge empty assistant messages, retain a rail through details, and update after a split", (t) => {
  const f = fixture(t);
  const chat = new Container();
  t.after(installTranscript(chat, () => theme));
  const first = f.tool("bash", { command: "first" });
  first.updateResult(result("first output"));
  const last = f.tool("bash", { command: "last" });
  last.updateResult(result("last output"));
  const edit = f.tool("edit", { path: "/tmp/example.js", edits: [{ oldText: "old", newText: "new" }] });
  edit.updateResult(result("Edited", { diff: "-1 old\n+1 new" }));
  const assistant = new host.AssistantMessageComponent();
  for (const component of [first, assistant, edit, last]) chat.addChild(component);
  const lines = plain(chat);
  assert.match(lines[0], /^┌▸ ✓ Bash first/);
  assert.match(lines[1], /^├▾ ✓ Edit/);
  assert.match(lines[2], /^│/);
  assert.match(lines.at(-3), /^└▾ ✓ Bash last/);
  assert.ok(lines.at(-1).includes("last output"));
  assert.ok(!lines.join("\n").includes("first output"));
  assert.equal(click(chat).handled, true);
  assert.match(plain(chat).find((line) => line.includes("first output")), /^│/);
  first.setExpanded(false);
  assistant.updateContent({ content: [{ type: "text", text: "Working on it" }], stopReason: "toolUse" });
  const split = plain(chat);
  assert.match(split[0], /^ ▾ ✓ Bash first/);
  assert.ok(split.some((line) => line.startsWith("Pi ") && line.includes("Working on it")));
  assert.ok(split.some((line) => line.startsWith("┌▾ ✓ Edit")));
  for (const width of [1, 2, 4, 8, 24, 80]) {
    assert.ok(chat.render(width).every((line) => visibleWidth(line) <= width));
  }
});

test("role labels and separators preserve Markdown Copy hit targets", (t) => {
  const chat = new Container();
  const copied = [];
  t.after(installTranscript(chat, () => theme));
  t.after(installCodePanels(() => theme, (text) => copied.push(text), () => {}));
  const code = "```text\n你好 👋\n```";
  chat.addChild(new host.UserMessageComponent(`Prompt\n\n${code}`));
  chat.addChild(new host.AssistantMessageComponent({ content: [{ type: "text", text: `Response\n\n${code}` }], stopReason: "stop" }));
  chat.addChild(new host.UserMessageComponent("Follow-up"));
  const lines = plain(chat);
  assert.match(lines[0], /^❯ Prompt/);
  assert.ok(lines.some((line) => line.startsWith("Pi Response")));
  assert.equal(lines.at(-2), "─".repeat(100));
  assert.match(lines.at(-1), /^❯ Follow-up/);
  for (const [y, line] of lines.entries()) {
    const x = line.indexOf("Copy");
    if (x < 0) continue;
    assert.equal(chat.handleMouse({ type: "click", button: "left", x, y, screenX: x, screenY: y, width: 100, height: lines.length }).handled, true);
  }
  assert.deepEqual(copied, ["你好 👋", "你好 👋"]);
});

test("native click and expansion preserve the full command and all output", (t) => {
  const f = fixture(t);
  const command = "python3 - <<'PY'\nprint('long command body')\nPY";
  const output = Array.from({ length: 40 }, (_, i) => `output-line-${i}`).join("\n");
  const component = f.tool("bash", { command, description: "Count source lines" });
  component.updateResult(result(output));
  assert.match(plain(component)[0], /Count source lines/);
  const compact = plain(component);
  assert.ok(!compact.join("\n").includes("output-line-0"));
  assert.equal(click(component).handled, true);
  assert.equal(component.expanded, true);
  const expanded = plain(component).join("\n");
  assert.ok(expanded.includes("long command body"));
  assert.ok(expanded.includes("output-line-0"));
  assert.ok(expanded.includes("output-line-39"));
  assert.ok(component.render(100).some((line) => line.includes("\x1b[48;")));
  component.setExpanded(false);
  assert.deepEqual(plain(component), compact);
  component.setExpanded(true);
  assert.equal(click(component).handled, true);
  assert.deepEqual(plain(component), compact);
});

test("errors remain visible when collapsed and expand to the original error output", (t) => {
  const f = fixture(t);
  const component = f.tool("bash", { command: "false", description: "Build extension" });
  component.updateResult({ ...result("compile log\n\nCommand exited with code 1"), isError: true });
  const collapsed = plain(component);
  assert.ok(collapsed.length <= 5);
  assert.match(collapsed[0], /✕.*Build extension.*exit code 1/);
  assert.ok(collapsed.join("\n").includes("compile log"));
  component.setExpanded(true);
  assert.ok(plain(component).join("\n").includes("compile log"));
});

test("native edit diffs stay open across click and global collapse without rereading the file", async (t) => {
  const f = fixture(t);
  const component = f.tool("edit", { path: "/tmp/nonexistent-compact-test.js", edits: [{ oldText: "old", newText: "new" }] });
  component.updateResult(result("Successfully replaced", { diff: "-1 old\n+1 new\n+2 another", firstChangedLine: 1 }));
  assert.match(plain(component)[0], /\+2 −1/);
  const before = plain(component).join("\n");
  assert.ok(before.includes("old"));
  assert.ok(before.includes("new"));
  assert.ok(before.includes("another"));
  assert.equal(component.expanded, false);
  assert.equal(click(component), undefined);
  assert.equal(component.expanded, false);
  component.setExpanded(true);
  assert.equal(plain(component).join("\n"), before);
  component.setExpanded(false);
  assert.equal(plain(component).join("\n"), before);
  await Promise.resolve();
  assert.equal(plain(component).join("\n"), before);
});

test("edit results use syntax-highlighted split or unified layouts without changing execution data", (t) => {
  const f = fixture(t);
  const args = { path: "/tmp/settings.js", edits: [{ oldText: "const retries = 3;", newText: "const retries = 5;" }] };
  const value = result("Edited", { diff: "-12 const retries = 3;\n+12 const retries = 5;", firstChangedLine: 12 });
  const original = structuredClone({ args, value });
  const component = f.tool("edit", args);
  component.updateResult(value);
  const split = plain(component, 160);
  assert.match(split[1], /Before.*│.*After/);
  assert.ok(split[2].includes("const retries = 3;") && split[2].includes("const retries = 5;"));
  assert.ok(component.render(160).join("\n").includes(highlighter.highlight("const retries = 5;", "javascript", theme)[0]));
  component.setExpanded(false);
  assert.deepEqual(plain(component, 160), split);
  const unified = plain(component, 100);
  assert.equal(unified.length, 3);
  assert.ok(unified.every((line) => !line.includes("│")));
  component.setExpanded(true);
  assert.deepEqual(plain(component, 160), split);
  assert.deepEqual({ args, value }, original);
});

test("edit Open uses the captured absolute path and line, with hover and one activation per click", (t) => {
  const f = fixture(t);
  const component = f.tool("edit", { path: "src/worker.py", edits: [{ oldText: "old", newText: "new" }] });
  component.updateResult(result("Edited", { diff: "-42 old\n+42 new" }));
  const header = plain(component)[0];
  const x = header.indexOf("↗ Open") + 1;
  assert.ok(x > 1);
  const event = { button: "left", x, y: 0, screenX: x + 10, screenY: 20, width: 100, height: 3 };
  component.handleMouse({ ...event, type: "move" });
  assert.deepEqual(f.hovered, [{ x: x + 10, y: 20 }]);
  for (const type of ["press", "release", "click"]) {
    const response = component.handleMouse({ ...event, type });
    assert.equal(response.handled, true);
    assert.equal(response.render, false);
  }
  assert.deepEqual(f.opened, [{ target: { path: "/tmp/src/worker.py", cwd: "/tmp", line: 42 }, point: { x: 109, y: 20 } }]);
  assert.equal(component.expanded, false);
  for (const modifier of ["shift", "ctrl", "alt"]) component.handleMouse({ ...event, type: "click", [modifier]: true });
  component.handleMouse({ ...event, type: "click", button: "right" });
  component.handleMouse({ ...event, type: "click", y: 1 });
  assert.equal(f.opened.length, 1);
  assert.ok(plain(component, 140)[1].includes("Before"));
});

test("Open stays aligned after resize and is absent for running, failed and unchanged edits", (t) => {
  const f = fixture(t);
  const args = { path: "/tmp/worker.py", edits: [{ oldText: "old", newText: "new" }] };
  const component = f.tool("edit", args);
  assert.ok(!plain(component)[0].includes("↗ Open"));
  component.updateResult(result("Edited", { diff: "-1 old\n+1 new" }));
  for (const width of [1, 2, 5, 14, 20, 40, 80, 119, 120, 160]) {
    const lines = plain(component, width);
    assert.ok(lines.every((line) => visibleWidth(line) <= width));
    if (!lines[0].includes("↗ Open")) continue;
    const x = lines[0].indexOf("↗ Open");
    component.handleMouse({ type: "click", button: "left", x, y: 0, screenX: x, screenY: 0, width, height: lines.length });
    assert.equal(f.opened.at(-1).point.x, x + 6);
  }
  for (const diff of ["", " 1 unchanged"]) {
    const unchanged = f.tool("edit", args);
    unchanged.updateResult(result("Edited", { diff }));
    assert.ok(!plain(unchanged)[0].includes("↗ Open"));
  }
  const failed = f.tool("edit", args);
  failed.updateResult({ ...result("File not found", { diff: "-1 old\n+1 new" }), isError: true });
  assert.ok(!plain(failed)[0].includes("↗ Open"));
});

test("long paths preserve the filename and command previews fit narrow widths", (t) => {
  const f = fixture(t);
  const path = "/home/example/very/long/project/subdirectory/你好/example-config.json";
  const read = f.tool("read", { path });
  read.updateResult(result("contents"));
  assert.match(plain(read, 55)[0], /example-config\.json/);
  const bash = f.tool("bash", { command: "printf '你好 👋'\nsecond-line" });
  bash.updateResult(result("hidden output"));
  for (const width of [1, 2, 4, 8, 12, 25, 50, 100]) {
    for (const component of [read, bash]) {
      const lines = component.render(width);
      assert.ok(lines.length <= 8);
      assert.ok(lines.every((line) => visibleWidth(line) <= width), `width ${width}: ${JSON.stringify(lines.map(stripTerminalSequences))}`);
    }
  }
});

test("long shell headers stay stable as command text arrives", (t) => {
  const f = fixture(t);
  for (const name of ["bash", "powershell"]) {
    const command = "cd /some/long/working/directory && python - <<'PY'\nprint(1)";
    const component = f.tool(name, { command });
    const header = plain(component, 40)[0];
    assert.match(header, /cd \/some\/long\/.*…\s*$/);
    component.updateArgs({ command: command + "\nprint(2)\nPY" });
    assert.equal(plain(component, 40)[0], header);
  }
});

test("both shells preview two command lines and the final three output lines", (t) => {
  const f = fixture(t);
  const command = Array.from({ length: 6 }, (_, i) => `command-line-${i}`).join("\n");
  const output = Array.from({ length: 7 }, (_, i) => `result-line-${i}`).join("\n");
  for (const name of ["bash", "powershell"]) {
    const args = { command, description: "Run sample" };
    const value = result(output);
    const original = structuredClone({ args, value });
    const component = f.tool(name, args);
    component.updateResult(value);
    const lines = plain(component);
    const text = lines.join("\n");
    assert.equal(lines.length, 8);
    assert.ok(lines[0].includes(`▾ ✓ ${name === "bash" ? "Bash" : "PowerShell"} Run sample`));
    assert.ok(lines[1].includes(name === "bash" ? "$ command-line-0" : "PS> command-line-0"));
    assert.ok(text.includes("command-line-1"));
    assert.ok(!text.includes("command-line-2"));
    assert.ok(!text.includes("result-line-3"));
    for (const i of [4, 5, 6]) assert.ok(text.includes(`result-line-${i}`));
    assert.match(lines[3], /4 more command lines/);
    assert.match(lines[4], /4 earlier output lines/);
    assert.ok(component.render(100).every((line) => line.includes("\x1b[48;")));
    component.setExpanded(true);
    const expanded = plain(component).join("\n");
    assert.ok(expanded.includes("command-line-5"));
    assert.ok(expanded.includes("result-line-0"));
    assert.deepEqual({ args, value }, original);
  }
});

test("shell previews bound wrapped ANSI and Unicode text by visual rather than logical lines", (t) => {
  const f = fixture(t);
  const component = f.tool("bash", { command: "echo " + "你好 👋 ".repeat(80), description: "Wrapped output" });
  component.updateResult(result("\x1b[32m" + "你好 👋 ".repeat(100) + "\x1b[0m"));
  for (const width of [1, 2, 4, 8, 12, 30, 80]) {
    const lines = component.render(width);
    assert.ok(lines.length <= 8, `height at width ${width}: ${lines.length}`);
    assert.ok(lines.every((line) => visibleWidth(line) <= width), `overflow at width ${width}`);
  }
});

test("shell previews update during streaming and reserve no blank output area", (t) => {
  const f = fixture(t);
  const component = f.tool("powershell", { command: "Get-Process" });
  component.markExecutionStarted();
  component.updateResult(result(""), true);
  assert.equal(component.render(80).length, 2);
  assert.match(plain(component)[0], /● PowerShell Get-Process/);
  assert.match(plain(component)[1], /PS> Get-Process/);
  component.updateResult(result("first-frame"), true);
  assert.ok(plain(component).join("\n").includes("first-frame"));
  component.updateResult(result("row-0\nrow-1\nrow-2\nrow-3\nrow-4"), true);
  const text = plain(component).join("\n");
  assert.ok(!text.includes("first-frame"));
  assert.ok(!text.includes("row-1"));
  assert.ok(text.includes("row-4"));
  component.updateResult(result(""));
  assert.equal(component.render(80).length, 2);
  assert.match(plain(component)[0], /✓/);
});

test("clicks on command and output preview lines use native expansion regions", (t) => {
  const f = fixture(t);
  const component = f.tool("bash", { command: "one\ntwo\nthree", description: "Sample" });
  component.updateResult(result("alpha\nbeta\ngamma\ndelta"));
  assert.equal(click(component, 1).handled, true);
  assert.equal(component.expanded, true);
  component.setExpanded(false);
  const lastLine = component.render(100).length - 1;
  assert.equal(click(component, lastLine).handled, true);
  assert.equal(component.expanded, true);
});

test("long edit diffs and edit errors remain visible at every expansion setting", (t) => {
  const f = fixture(t);
  const component = f.tool("edit", { path: "/tmp/long-edit.js", edits: [{ oldText: "old", newText: "new" }] });
  const diff = "-1 old\n" + Array.from({ length: 45 }, (_, i) => `+${i + 1} new-value-${i}`).join("\n");
  component.updateResult(result("Edited", { diff, firstChangedLine: 1 }));
  for (const expanded of [false, true, false]) {
    component.setExpanded(expanded);
    const text = plain(component).join("\n");
    assert.ok(text.includes("new-value-0"));
    assert.ok(text.includes("new-value-44"));
  }
  for (const width of [1, 2, 4, 8, 30, 80]) {
    assert.ok(component.render(width).every((line) => visibleWidth(line) <= width), `edit overflow at width ${width}`);
  }
  component.updateResult({ ...result("Replacement text was not found\nOriginal file was not modified"), isError: true });
  assert.match(plain(component)[0], /✕/);
  assert.ok(plain(component).join("\n").includes("Original file was not modified"));
});

test("truncated shell output keeps warning summaries and native full-output metadata", (t) => {
  const f = fixture(t);
  const component = f.tool("bash", { command: "produce-large-output" });
  component.updateResult(result("first\nsecond\nthird\nlast", {
    truncation: { truncated: true, truncatedBy: "lines", outputLines: 4, totalLines: 100 },
    fullOutputPath: "/tmp/compact-original-output.log",
  }));
  assert.match(plain(component)[0], /truncated/);
  component.setExpanded(true);
  assert.ok(plain(component).join("\n").includes("/tmp/compact-original-output.log"));
});

test("summaries distinguish complete results, limits, context and images", () => {
  const summary = (name, args, text, details) => extension.resultSummary(name, args, result(text, details), false).text;
  assert.equal(summary("ls", {}, "a\nb"), "2 entries");
  assert.equal(summary("ls", {}, "(empty directory)"), "0 entries");
  assert.equal(summary("find", {}, "No files found matching pattern"), "0 files");
  assert.equal(summary("grep", {}, "a.js:1: foo\na.js:2: foo"), "2 matches");
  assert.equal(summary("grep", { context: 2 }, "a.js-1- context\na.js:2: foo"), "");
  assert.equal(summary("ls", {}, "a\nb\n\n[limit reached]", { entryLimitReached: 2 }), "limit 2");
  assert.equal(summary("find", {}, "a", { resultLimitReached: 1 }), "limit 1");
  assert.equal(summary("grep", {}, "a.js:1: foo", { matchLimitReached: 1 }), "limit 1");
  assert.equal(summary("grep", {}, "a.js:1: foo", { linesTruncated: true }), "lines truncated");
  assert.equal(summary("read", {}, "part of file", { truncation: { truncated: true } }), "truncated");
  assert.equal(summary("bash", {}, "Started job", { background_job: "bg4" }), "bg4 started");
  assert.equal(extension.resultSummary("read", {}, { content: [{ type: "image", data: "data", mimeType: "image/png" }] }, false).text, "image");
});

test("running rows update the elapsed time and stop ticking on completion", (t) => {
  t.mock.timers.enable({ apis: ["setInterval", "Date"] });
  const f = fixture(t);
  const component = f.tool("bash", { command: "test-command" });
  component.markExecutionStarted();
  assert.match(plain(component)[0], /●.*0\.0s/);
  const renders = f.renders;
  t.mock.timers.tick(2000);
  assert.ok(f.renders > renders);
  assert.match(plain(component)[0], /2\.0s/);
  component.updateResult(result("done", undefined, 2300));
  assert.match(plain(component)[0], /✓.*2\.3s/);
  const finishedRenders = f.renders;
  t.mock.timers.tick(5000);
  assert.equal(f.renders, finishedRenders);
});

test("theme changes rebuild compact and expanded surfaces without a fixed palette", (t) => {
  const f = fixture(t);
  const component = f.tool("ls", {});
  component.updateResult(result("one\ntwo"));
  const compactDark = component.render(80);
  component.setExpanded(true);
  const dark = component.render(80);
  setThemeInstance(getThemeByName("light"));
  try {
    component.invalidate();
    assert.notDeepEqual(component.render(80), dark);
    component.setExpanded(false);
    assert.notDeepEqual(component.render(80), compactDark);
  } finally {
    setThemeInstance(getThemeByName("dark"));
  }
});

test("spacing adapter leaves other renderer definitions untouched and restores methods", () => {
  const prototype = host.ToolExecutionComponent.prototype;
  const originalRender = prototype.render;
  const originalMouse = prototype.handleMouse;
  const native = host.createLsToolDefinition("/tmp");
  const ui = { requestRender() {} };
  const component = new host.ToolExecutionComponent("ls", "unmodified", {}, { showImages: false }, native, ui, "/tmp");
  component.updateResult(result("one"));
  const before = component.render(60);
  const dispose = extension.installCompactSpacing();
  assert.deepEqual(component.render(60), before);
  dispose();
  assert.equal(prototype.render, originalRender);
  assert.equal(prototype.handleMouse, originalMouse);
});

test("renderer resolver only changes standard tools and never registers execution overrides", async () => {
  let resolve;
  await extension.default({
    registerToolRenderer(resolver) { resolve = resolver; },
    on() {},
    registerTool() { assert.fail("must not override tool execution"); },
  });
  const special = { renderCall: () => new Text("special"), renderResult: () => new Container() };
  assert.equal(resolve("Agent", () => special), special);
  assert.equal(resolve("bg_status", () => special), special);
  const native = host.createLsToolDefinition("/tmp");
  const compact = resolve("ls", () => native);
  assert.equal(compact.execute, native.execute);
  assert.equal(compact.renderShell, "self");
});

test("invalid completed arguments remain visible without crashing the native error display", (t) => {
  const f = fixture(t);
  const native = host.createReadToolDefinition("/tmp");
  const renderer = extension.createCompactRenderers("read", native, f.clock, highlighter, f.actions);
  const partial = new host.ToolExecutionComponent("read", "partial", {}, { showImages: false }, renderer, f.ui, "/tmp");
  assert.match(plain(partial)[0], /○.*…/);
  partial.setArgsComplete();
  assert.match(plain(partial)[0], /invalid path: undefined/);
  partial.updateResult({ ...result("Validation failed: path must be a string"), isError: true });
  assert.match(plain(partial)[0], /✕.*invalid path/);
  partial.setExpanded(true);
  assert.ok(plain(partial).join("\n").includes("Validation failed: path must be a string"));
});

test("empty and whitespace grep patterns remain valid display values", (t) => {
  const f = fixture(t);
  for (const pattern of ["", " ", "\\s+"]) {
    const component = f.tool("grep", { pattern });
    component.updateResult(result("a.js:1: match"));
    assert.equal(component.render(80).length, 1);
    assert.ok(plain(component)[0].includes(JSON.stringify(pattern)));
  }
  const component = f.tool("find", { pattern: "*.js", path: null });
  assert.match(plain(component)[0], /invalid path: null/);
});

test("write counts do not add a line for the final newline or an empty file", () => {
  for (const [content, expected] of [["", "0 lines"], ["a", "1 line"], ["a\n", "1 line"], ["a\nb", "2 lines"], ["a\nb\n", "2 lines"], ["a\n\n", "2 lines"]]) {
    assert.equal(extension.resultSummary("write", { content }, result("Written"), false).text, expected);
  }
});

test("expanded running shells do not leave native timer callbacks after collapse and completion", (t) => {
  t.mock.timers.enable({ apis: ["setInterval", "Date"] });
  const f = fixture(t);
  const component = f.tool("bash", { command: "stream-output" });
  component.markExecutionStarted();
  component.updateResult(result("partial output"), true);
  component.setExpanded(true);
  t.mock.timers.tick(1000);
  component.setExpanded(false);
  component.updateResult(result("completed output"));
  const renders = f.renders;
  t.mock.timers.tick(5000);
  assert.equal(f.renders, renders);
});

test("image results stay compact until expanded and retain native inline images", (t) => {
  const f = fixture(t);
  const capabilities = getCapabilities();
  setCapabilities({ images: "kitty", trueColor: true, hyperlinks: false });
  try {
    const component = f.tool("read", { path: "/tmp/pixel.png" });
    component.setShowImages(true);
    component.updateResult({ content: [{ type: "image", mimeType: "image/png", data: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j/a0AAAAASUVORK5CYII=" }] });
    assert.equal(component.render(80).length, 1);
    assert.match(plain(component)[0], /image/);
    component.setExpanded(true);
    assert.ok(component.render(80).some((line) => line.includes("\x1b_G")));
  } finally {
    setCapabilities(capabilities);
  }
});
