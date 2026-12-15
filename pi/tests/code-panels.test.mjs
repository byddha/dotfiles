import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { test } from "node:test";
import { alias, importPkg } from "./pi-runtime.mjs";

const extension = await importPkg("lib/code-panels.js");
const { default: tuiChrome } = await importPkg("extensions/tui-chrome.js");
const { createActionToast } = await importPkg("lib/action-toast.js");
const { installLinkHover } = await importPkg("lib/link-hover.js");
const { Markdown, TuiAltScreen, hyperlink, stripTerminalSequences, visibleWidth } = await import(pathToFileURL(alias["@earendil-works/pi-tui"]));
const { getMarkdownTheme, getThemeByName, initTheme, setThemeInstance, setTerminalColors, theme: activeTheme } = await import(new URL("./modes/interactive/theme/theme.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
initTheme("dark", false);

function fixture(run) {
  const theme = getThemeByName("dark");
  const copied = [];
  const dispose = extension.installCodePanels(() => theme, (code) => copied.push(code), () => {});
  try {
    run({ theme, copied, markdown: (source, padding = 0) => new Markdown(source, padding, 0, getMarkdownTheme()) });
  } finally {
    dispose();
  }
}

function click(markdown, lines, occurrence = 0) {
  const headers = lines.map(stripTerminalSequences).map((line, y) => ({ line, y })).filter(({ line }) => line.includes("Copy"));
  const { line, y } = headers[occurrence];
  const x = line.lastIndexOf("Copy");
  for (const type of ["press", "release", "click"]) {
    assert.equal(markdown.handleMouse({ type, button: "left", x, y }).handled, true);
  }
}

test("panels have no fences or borders and fit narrow and wide widths", () => {
  fixture(({ markdown }) => {
    for (const width of [1, 2, 4, 5, 9, 10, 20, 80]) {
      const component = markdown('```bash\nprintf "你好 👋"\n```');
      const lines = component.render(width);
      assert.ok(lines.every((line) => visibleWidth(line) <= width), `width ${width}`);
      const plain = lines.map(stripTerminalSequences).join("\n");
      assert.ok(!plain.includes("```"));
      assert.ok(!/[╭╮╰╯│─]/.test(plain));
      assert.ok(lines.some((line) => line.includes("\x1b[48;")));
    }
  });
});

test("copy works with nested lists, quotes, padding and repeated cached blocks", () => {
  fixture(({ markdown, copied }) => {
    const sources = [
      '```bash\necho first\n```\n\n```bash\necho second\n```',
      '- Example\n\n  ```bash\n  echo first\n  ```\n\n  ```bash\n  echo second\n  ```',
      '> ```bash\n> echo first\n> ```\n>\n> ```bash\n> echo second\n> ```',
      '```bash\necho first\n```\n\n```bash\necho first\n```',
      '```bash\necho first\n```\n\n```bash\necho second\n```\n\n[reference]: https://example.com',
    ];
    for (const source of sources) {
      const component = markdown(source, 1);
      for (const width of [40, 80]) {
        const lines = component.render(width);
        assert.ok(lines.every((line) => visibleWidth(line) <= width));
        click(component, lines, 0);
        click(component, lines, 1);
        assert.deepEqual(copied.splice(0), extension.codeBlocks(source).map(({ code }) => code));
        click(component, component.render(width));
        assert.equal(copied.pop(), "echo first");
      }
    }
  });
});

test("copy preserves tabs and ignores clicks outside the button", () => {
  fixture(({ markdown, copied }) => {
    const component = markdown('```js\n\tconsole.log("hello");\n```');
    const lines = component.render(60);
    click(component, lines);
    assert.deepEqual(copied, ['\tconsole.log("hello");']);
    assert.equal(component.handleMouse({ type: "click", button: "left", x: 0, y: 0 }), undefined);
    assert.equal(component.handleMouse({ type: "click", button: "right", x: 54, y: 0 }), undefined);
  });
});

test("streaming updates and invalidation keep copy targets current", () => {
  fixture(({ markdown, copied }) => {
    const component = markdown('```bash\necho fir');
    click(component, component.render(50));
    component.setText('```bash\necho first\n``');
    click(component, component.render(50));
    component.setText('```bash\necho first\n```\n\nText\n\n```ini\nx = true\n```');
    click(component, component.render(50), 1);
    component.invalidate();
    click(component, component.render(50), 0);
    assert.deepEqual(copied, ["echo fir", "echo first", "x = true", "echo first"]);
  });
});

test("explicit filenames are displayed; plain code does not gain a guessed filename", () => {
  fixture(({ markdown }) => {
    const source = '```ini filename="config.ini"\nx = true\n```';
    const header = stripTerminalSequences(markdown(source).render(60)[0]);
    assert.ok(header.includes("config.ini · ini"));
    assert.ok(!stripTerminalSequences(markdown('```ini\nx = true\n```').render(60)[0]).includes("config.ini"));
  });
});

test("ordinary Markdown is unchanged and hooks restore on disposal", () => {
  const source = "## Heading\n\nSome **bold** and `inline code`.";
  const original = Markdown.prototype.renderToken;
  const before = new Markdown(source, 0, 0, getMarkdownTheme()).render(60);
  fixture(({ markdown }) => assert.deepEqual(markdown(source).render(60), before));
  assert.equal(Markdown.prototype.renderToken, original);
  assert.equal(Object.hasOwn(Markdown.prototype, "handleMouse"), false);
});


test("Copy identifies originals that differ only by tabs versus spaces", () => {
  fixture(({ markdown, copied }) => {
    const component = markdown('```js\n\tfoo()\n```\n\n```js\n   foo()\n```');
    const lines = component.render(60);
    click(component, lines, 0);
    click(component, lines, 1);
    assert.deepEqual(copied, ["\tfoo()", "   foo()"]);
  });
});

test("existing components invalidate when hooks are installed and disposed", () => {
  const component = new Markdown('```bash\necho hello\n```', 0, 0, getMarkdownTheme());
  const native = component.render(60);
  const theme = getThemeByName("dark");
  for (let iteration = 0; iteration < 2; iteration++) {
    const copied = [];
    const dispose = extension.installCodePanels(() => theme, (code) => copied.push(code), () => {});
    try {
      click(component, component.render(60));
      assert.deepEqual(copied, ["echo hello"]);
    } finally {
      dispose();
    }
    assert.deepEqual(component.render(60), native);
  }
});

test("backgrounds follow live theme and terminal color changes", () => {
  const dark = getThemeByName("dark");
  const dispose = extension.installCodePanels(() => activeTheme, () => {}, () => {});
  try {
    const component = new Markdown('```bash\necho hello\n```', 0, 0, getMarkdownTheme());
    setThemeInstance(dark);
    setTerminalColors({ background: { r: 10, g: 15, b: 20 } });
    const first = component.render(60);
    setTerminalColors({ background: { r: 60, g: 65, b: 70 } });
    component.invalidate();
    const second = component.render(60);
    assert.notEqual(first[0], second[0]);
    setThemeInstance(getThemeByName("light"));
    component.invalidate();
    assert.notEqual(second[0], component.render(60)[0]);
  } finally {
    dispose();
    setTerminalColors({});
    setThemeInstance(dark);
  }
});

test("keyboard command offers original code blocks without modifying the message", async () => {
  let command;
  tuiChrome({ on() {}, registerCommand(name, definition) {
    assert.equal(name, "copy-code");
    command = definition;
  } });
  const text = '```bash\necho first\n```\n\n```ini\nx = true\n```';
  let options;
  await command.handler("", {
    mode: "tui",
    sessionManager: { getBranch: () => [{ type: "message", message: { role: "assistant", content: [{ type: "text", text }] } }] },
    ui: { async select(_title, choices) { options = choices; } },
  });
  assert.deepEqual(options, ["1. bash — echo first", "2. ini — x = true"]);
});

function toastFixture(t, columns = 80, rows = 24) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const overlays = [];
  const tui = {
    terminal: { columns, rows },
    showOverlay(component, options) {
      const entry = { component, options, hidden: false };
      overlays.push(entry);
      return { hide() { entry.hidden = true; } };
    },
  };
  const toast = createActionToast(tui, () => getThemeByName("dark"));
  t.after(() => toast.dispose());
  return { toast, overlays };
}

test("copy toast appears beside the button without capturing focus and expires after two seconds", (t) => {
  const { toast, overlays } = toastFixture(t);
  toast.show("✓ Copied", "success", { x: 75, y: 10 });
  const { component, options } = overlays[0];
  assert.deepEqual(options, { row: 9, col: 65, width: 10, nonCapturing: true });
  assert.equal(stripTerminalSequences(component.render(10)[0]), " ✓ Copied ");
  t.mock.timers.tick(1999);
  assert.equal(overlays[0].hidden, false);
  t.mock.timers.tick(1);
  assert.equal(overlays[0].hidden, true);
});

test("repeated copies replace the toast and restart its expiration", (t) => {
  const { toast, overlays } = toastFixture(t);
  toast.show("✓ Copied", "success", { x: 75, y: 10 });
  t.mock.timers.tick(1500);
  toast.show("✓ Copied", "success", { x: 60, y: 15 });
  assert.equal(overlays[0].hidden, true);
  assert.equal(overlays[1].options.row, 14);
  t.mock.timers.tick(500);
  assert.equal(overlays[1].hidden, false);
  t.mock.timers.tick(1500);
  assert.equal(overlays[1].hidden, true);
});

test("toast stays within terminal bounds and keyboard copies use a bottom-right overlay", (t) => {
  const { toast, overlays } = toastFixture(t, 5, 3);
  toast.show("✓ Copied", "success", { x: 1, y: 0 });
  assert.deepEqual(overlays[0].options, { row: 1, col: 0, width: 5, nonCapturing: true });
  assert.ok(visibleWidth(overlays[0].component.render(5)[0]) <= 5);
  toast.show("✓ Copied", "success");
  assert.deepEqual(overlays[1].options, { anchor: "bottom-right", width: 5, nonCapturing: true });
});

test("toast disposal cancels timers and ignores copies completing after shutdown", (t) => {
  const { toast, overlays } = toastFixture(t);
  toast.show("✓ Copied", "success", { x: 75, y: 10 });
  toast.dispose();
  assert.equal(overlays[0].hidden, true);
  toast.show("✓ Copied", "success", { x: 75, y: 10 });
  t.mock.timers.tick(3000);
  assert.equal(overlays.length, 1);
});

test("Copy and editor feedback reuse one noncapturing toast with safe error text", (t) => {
  const { toast, overlays } = toastFixture(t);
  toast.show("✓ Copied", "success", { x: 75, y: 10 });
  toast.show("↗ Opening in Nvim", "success", { x: 75, y: 10 });
  assert.equal(overlays[0].hidden, true);
  assert.match(stripTerminalSequences(overlays[1].component.render(30)[0]), /Opening in Nvim/);
  toast.show("✕ Missing:\nfile\x1b[31m.ts", "error", { x: 75, y: 10 });
  assert.equal(overlays[1].hidden, true);
  const line = overlays[2].component.render(40)[0];
  assert.ok(!stripTerminalSequences(line).includes("\n"));
  assert.ok(!line.includes("\x1b[31m"));
  assert.equal(overlays[2].options.nonCapturing, true);
});

test("copy callbacks receive screen coordinates aligned with the button", () => {
  const copies = [];
  const dispose = extension.installCodePanels(() => getThemeByName("dark"), (code, point) => copies.push({ code, point }), () => {});
  try {
    const component = new Markdown('```bash\necho hello\n```', 1, 0, getMarkdownTheme());
    const lines = component.render(60);
    const x = stripTerminalSequences(lines[0]).lastIndexOf("Copy");
    component.handleMouse({ type: "click", button: "left", x, y: 0, screenX: x + 10, screenY: 5 });
    assert.deepEqual(copies, [{ code: "echo hello", point: { x: x + 14, y: 5 } }]);
  } finally {
    dispose();
  }
});

function pointerFixture(t, supported) {
  const prototype = TuiAltScreen.prototype;
  const names = ["handleMouseEvent", "handleViewportInput", "doRender", "beforeTerminalStop"];
  const originals = Object.fromEntries(names.map((name) => [name, prototype[name]]));
  const pointer = {};
  const theme = getThemeByName("dark");
  const disposePanels = extension.installCodePanels(() => theme, () => {}, (point) => { pointer.point = point; });
  const component = new Markdown('```bash\necho hello\n```', 0, 0, getMarkdownTheme());
  const lines = component.render(60);
  const writes = [];
  const previews = [];
  const renderer = Object.assign(Object.create(prototype), {
    children: [],
    stopped: false,
    previousScreen: [hyperlink("link", "https://example.com"), ...lines],
    terminal: { columns: 60, rows: 24, write(text) { writes.push(text); } },
    showOverlay(_component, options) {
      const preview = { options, hidden: false };
      previews.push(preview);
      return { hide() { preview.hidden = true; } };
    },
  });
  Object.assign(prototype, {
    handleMouseEvent(event) {
      if (event.y !== 1) return;
      component.handleMouse({ type: "move", button: "none", x: event.x, y: 0, screenX: event.x, screenY: event.y });
    },
    handleViewportInput() {},
    doRender() {},
    beforeTerminalStop() {},
  });
  const disposeHover = installLinkHover(renderer, () => theme, supported, pointer);
  t.after(() => {
    disposeHover();
    disposePanels();
    Object.assign(prototype, originals);
  });
  return { renderer, writes, previews, move: (x, y) => renderer.handleMouseEvent({ button: 35, release: false, x, y }) };
}

test("link and Copy hover share pointer ownership and restore the cursor on exit", (t) => {
  const { move, writes, previews } = pointerFixture(t, true);
  move(1, 0);
  assert.deepEqual(writes, ["\x1b]22;pointer\x1b\\"]);
  assert.equal(previews.length, 1);
  move(55, 1);
  assert.equal(previews[0].hidden, true);
  assert.equal(previews.length, 1);
  assert.equal(writes.length, 1);
  move(56, 1);
  assert.equal(writes.length, 1);
  move(10, 1);
  assert.deepEqual(writes, ["\x1b]22;pointer\x1b\\", "\x1b]22;default\x1b\\"]);
  move(55, 1);
  move(1, 0);
  assert.equal(writes.length, 3);
});

test("Copy pointer clears when its screen row changes or terminal input leaves hover", (t) => {
  const { renderer, move, writes } = pointerFixture(t, true);
  move(55, 1);
  renderer.previousScreen[1] = "ordinary text";
  renderer.doRender();
  assert.deepEqual(writes, ["\x1b]22;pointer\x1b\\", "\x1b]22;default\x1b\\"]);
  move(1, 0);
  renderer.handleViewportInput("a");
  assert.equal(writes.at(-1), "\x1b]22;default\x1b\\");
});

test("unsupported terminals receive no pointer escape sequences", (t) => {
  const { move, writes } = pointerFixture(t, false);
  move(55, 1);
  move(10, 1);
  assert.deepEqual(writes, []);
});
