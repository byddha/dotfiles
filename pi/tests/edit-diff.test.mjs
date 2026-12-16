import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { after, before, test } from "node:test";
import { alias, importPkg } from "./pi-runtime.mjs";

const { createEditDiff, parseEditDiff } = await importPkg("lib/edit-diff.js");
const { createCodeHighlighter } = await importPkg("lib/shiki.js");
const host = await import(pathToFileURL(alias["@earendil-works/pi-coding-agent"]));
const { Box, backgroundAnsi, getTerminalColorMode, mixColors, parseColor, stripTerminalSequences, visibleWidth, wrapTextWithAnsi } = await import(pathToFileURL(alias["@earendil-works/pi-tui"]));
const { terminalBackground } = await importPkg("lib/terminal.js");
const { theme, getThemeByName, setThemeInstance } = await import(new URL("./modes/interactive/theme/theme.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
const { generateDiffString } = await import(new URL("./core/tools/edit-diff.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
host.initTheme("dark", false);
let highlighter;
before(async () => { highlighter = await createCodeHighlighter(); });
after(() => highlighter?.dispose());

function view(diff, path = "/tmp/example.js") {
  return createEditDiff(diff, path, theme, highlighter);
}

function plain(component, width = 140) {
  return component.render(width).map(stripTerminalSequences);
}

function diffPalette() {
  const body = mixColors(terminalBackground(), theme.colors.text, 0.05, "srgb");
  const ansi = (color) => backgroundAnsi(color, getTerminalColorMode());
  const light = theme.appearance === "light";
  const removeFg = parseColor(light ? "#A12622" : "#F28B82");
  const addFg = parseColor(light ? "#174EA6" : "#8AB4F8");
  return {
    body: ansi(body),
    remove: ansi(light ? mixColors(body, parseColor("#FCE8E6"), 0.9, "srgb") : parseColor("#3C0000")),
    add: ansi(light ? mixColors(body, parseColor("#D2E3FC"), 0.9, "srgb") : parseColor("#041E49")),
    bodyColor: body,
    removeFg,
    addFg,
  };
}

function backgroundCells(line) {
  const cells = [];
  let background;
  for (const part of line.split(/(\x1b\[[\d;]*m)/)) {
    if (part.startsWith("\x1b[")) {
      if (/^\x1b\[48;/.test(part)) background = part;
      else if (/^\x1b\[(?:0|49)?m$/.test(part)) background = undefined;
    } else {
      for (const character of part) cells.push(background);
    }
  }
  return cells;
}

test("native numbered diffs retain both line numbers across insertions, deletions and omitted context", () => {
  const before = Array.from({ length: 60 }, (_, i) => `const line${i + 1} = ${i + 1};`);
  const after = before.filter((_, index) => ![29, 30, 31].includes(index));
  after.splice(9, 0, "const addedA = 10;", "const addedB = 11;");
  after[after.indexOf("const line50 = 50;")] = "const line50 = 500;";
  const { diff } = generateDiffString(before.join("\n") + "\n", after.join("\n") + "\n", 2);
  const rows = parseEditDiff(diff);
  assert.ok(rows.some((row) => row.type === "gap"));
  for (const [line, oldNumber, newNumber] of [[8, 8, 8], [10, 10, 12], [33, 33, 32], [48, 48, 47], [51, 51, 50]]) {
    const row = rows.find((entry) => entry.type === "context" && entry.text === `const line${line} = ${line};`);
    assert.equal(row.oldNumber, oldNumber);
    assert.equal(row.newNumber, newNumber);
  }
  const text = plain(view(diff)).join("\n");
  assert.ok(text.includes("const addedA = 10;"));
  assert.ok(text.includes("const line30 = 30;"));
  assert.ok(text.includes("const line50 = 500;"));
});

test("editor targets use the first changed position in the current file, including pure deletions", () => {
  for (const [diff, line] of [
    [" 38 context\n-39 old\n-40 old\n+39 new", 39],
    [" 38 context\n+39 inserted\n 39 context", 39],
    [" 38 context\n-39 removed\n 40 context", 39],
    ["-1 removed", 1], ["+1 inserted", 1], ["", undefined], [" 1 unchanged", undefined],
  ]) assert.equal(view(diff).firstChangedLine, line);
});

test("the layout switches at available width and switches back on resize", () => {
  const component = view("-12 const retries = 3;\n+12 const retries = 5;");
  const split = plain(component, 120);
  assert.match(split[0], /Before.*│.*After/);
  assert.ok(split[1].includes("const retries = 3;") && split[1].includes("const retries = 5;"));
  const unified = plain(component, 119);
  assert.equal(unified.length, 2);
  assert.ok(unified.every((line) => !line.includes("│")));
  assert.match(unified[0], /−12 const retries = 3;/);
  assert.match(unified[1], /\+12 const retries = 5;/);
  assert.deepEqual(plain(component, 120), split);
});

test("unequal change blocks align replacements and leave the missing side empty", () => {
  const component = view(" 10 start\n-11 oldA\n-12 oldB\n+11 newA\n+12 newB\n+13 newC\n 13 end");
  const lines = plain(component);
  assert.ok(lines.some((line) => line.includes("oldA") && line.includes("newA")));
  assert.ok(lines.some((line) => line.includes("oldB") && line.includes("newB")));
  const insertion = lines.find((line) => line.includes("newC")).split(" │ ");
  assert.equal(insertion[0].trim(), "");
  assert.match(insertion[1], /\+13 newC/);
  const context = lines.find((line) => line.includes("end")).split(" │ ");
  assert.match(context[0], /13 end/);
  assert.match(context[1], /14 end/);
});

test("pure additions, removals, empty code lines and literal ellipses remain visible", () => {
  for (const diff of ["+1 first\n+2 \n+3 last", "-1 first\n-2 \n-3 last"]) {
    const component = view(diff);
    for (const width of [80, 140]) {
      const lines = plain(component, width);
      assert.ok(lines.some((line) => line.includes("first")));
      assert.ok(lines.some((line) => line.includes("last")));
      assert.equal(lines.length, width >= 120 ? 4 : 3);
    }
  }
  const rows = parseEditDiff("  ...\n 1 ...\n-2 old\n+2 new");
  assert.equal(rows[0].type, "gap");
  assert.equal(rows[1].type, "context");
  assert.equal(rows[1].text, "...");
});

test("long lines wrap independently instead of hiding source behind ellipses", () => {
  const before = "x".repeat(240);
  const after = "y".repeat(90);
  const lines = plain(view(`-1 ${before}\n+1 ${after}`), 120).slice(1);
  assert.ok(lines.length > 2);
  const oldSource = lines.map((line) => line.split(" │ ")[0].slice(3).trimEnd()).join("");
  const newSource = lines.map((line) => line.split(" │ ")[1].slice(3).trimEnd()).join("");
  assert.equal(oldSource, before);
  assert.equal(newSource, after);
  assert.ok(lines.at(-1).split(" │ ")[1].trim() === "");
  assert.ok(lines.every((line) => visibleWidth(line) === 120));
});

test("both layouts preserve Shiki syntax colors instead of tinting source text", () => {
  const before = "const enabled = false;";
  const after = "const enabled = true;";
  const component = view(`-1 ${before}\n+1 ${after}`);
  const expectedBefore = highlighter.highlight(before, "javascript", theme)[0];
  const expectedAfter = highlighter.highlight(after, "javascript", theme)[0];
  assert.notEqual(expectedBefore, before);
  assert.notEqual(expectedAfter, after);
  for (const width of [80, 140]) {
    const text = component.render(width).join("\n");
    assert.ok(text.includes(expectedBefore));
    assert.ok(text.includes(expectedAfter));
  }
});

test("changed cells have full-width red and blue backgrounds while context, headers and gaps stay neutral", () => {
  const palette = diffPalette();
  assert.notEqual(palette.remove, palette.add);
  assert.notEqual(palette.remove, palette.body);
  assert.notEqual(palette.add, palette.body);
  const component = view(" 1 start\n-2 old\n+2 new\n 3 end\n  ...");
  const split = component.render(140);
  const cells = backgroundCells(split[2]);
  assert.deepEqual(cells.slice(0, 68), Array(68).fill(palette.remove));
  assert.deepEqual(cells.slice(68, 71), Array(3).fill(palette.body));
  assert.deepEqual(cells.slice(71), Array(69).fill(palette.add));
  for (const index of [0, 1, 3, 4]) {
    assert.ok(backgroundCells(split[index]).every((bg) => bg !== palette.remove && bg !== palette.add));
  }
  const unified = component.render(80);
  assert.deepEqual(backgroundCells(unified[1]), Array(80).fill(palette.remove));
  assert.deepEqual(backgroundCells(unified[2]), Array(80).fill(palette.add));
  assert.deepEqual(component.render(140), split);
});

test("the blue and coral markers and fills stay active across theme changes in both layouts", () => {
  const component = view("-1 old\n+1 new");
  try {
    for (const name of ["dark", "light"]) {
      setThemeInstance(getThemeByName(name));
      const palette = diffPalette();
      const split = component.render(140);
      assert.ok(split[0].includes(theme.style("Before", { fg: palette.removeFg })));
      assert.ok(split[0].includes(theme.style("After", { fg: palette.addFg })));
      const rows = component.render(80);
      assert.ok(rows[0].startsWith(palette.remove + theme.style("−1 ", { fg: palette.removeFg })));
      assert.ok(rows[1].startsWith(palette.add + theme.style("+1 ", { fg: palette.addFg })));
    }
  } finally {
    setThemeInstance(getThemeByName("dark"));
  }
});

test("wrapped changes, empty changed lines and unmatched sides shade only their own visual cells", () => {
  const palette = diffPalette();
  const lines = view(`-1 ${"x".repeat(150)}\n+1 y\n+2 `).render(120).slice(1);
  for (const line of lines) {
    const cells = backgroundCells(line);
    const text = stripTerminalSequences(line);
    assert.ok(cells.slice(0, 58).every((bg) => text.slice(0, 58).trim() ? bg === palette.remove : bg !== palette.remove && bg !== palette.add));
    const right = cells.slice(61);
    const added = Boolean(text.slice(61).trim());
    assert.ok(right.every((bg) => added ? bg === palette.add : bg !== palette.remove && bg !== palette.add));
    assert.ok(cells.slice(58, 61).every((bg) => bg !== palette.remove && bg !== palette.add));
  }
  for (const [diff, color, start] of [["+1 ", palette.add, 71], ["-1 ", palette.remove, 0]]) {
    const split = backgroundCells(view(diff).render(140)[1]);
    assert.ok(split.slice(start, start === 0 ? 68 : 140).every((bg) => bg === color));
    assert.deepEqual(backgroundCells(view(diff).render(80)[0]), Array(80).fill(color));
  }
});

test("ANSI resets and tiny widths cannot erase change backgrounds or leak into outer padding", () => {
  const palette = diffPalette();
  const resetHighlighter = {
    highlight(code) { return code.split("\n").map((line) => line.slice(0, 1) + "\x1b[0m" + line.slice(1) + "\x1b[49m"); },
  };
  const component = createEditDiff("-1 old code\n+1 new code", "/tmp/reset.js", theme, resetHighlighter);
  for (const width of [1, 2, 3, 12, 80]) {
    const lines = component.render(width);
    assert.deepEqual(backgroundCells(lines[0]), Array(width).fill(palette.remove));
    assert.deepEqual(backgroundCells(lines[1]), Array(width).fill(palette.add));
  }
  const box = new Box(2, 0, (line) => theme.style(line, { bg: palette.bodyColor }));
  box.addChild(component);
  const cells = backgroundCells(box.render(144)[1]);
  assert.deepEqual(cells.slice(0, 2), Array(2).fill(palette.body));
  assert.deepEqual(cells.slice(-2), Array(2).fill(palette.body));
  assert.deepEqual(cells.slice(70, 73), Array(3).fill(palette.body));
});

test("file extensions select Shiki grammars and unknown extensions remain explicit plain text", () => {
  for (const [path, language, code] of [
    ["/tmp/settings.json", "json", '{"enabled": true}'],
    ["/tmp/example.py", "python", 'print("hello")'],
    ["/tmp/test.sh", "bash", 'echo "$HOME" # comment'],
    ["/tmp/example.unsupported", "text", "ordinary prose"],
  ]) {
    const component = view(`+1 ${code}`, path);
    const expected = highlighter.highlight(code, language, theme)[0];
    assert.ok(component.render(100).join("\n").includes(expected), path);
  }
});

test("multiline syntax state is preserved within each side and reapplied on every row", () => {
  const before = "/* open\nold comment\nclose */\nconst enabled = false;";
  const after = "/* open\nnew comment\nclose */\nconst enabled = false;";
  const { diff } = generateDiffString(before, after);
  const component = view(diff);
  const expectedOld = wrapTextWithAnsi(highlighter.highlight(before, "javascript", theme).join("\n"), 100);
  const expectedNew = wrapTextWithAnsi(highlighter.highlight(after, "javascript", theme).join("\n"), 100);
  for (const width of [100, 160]) {
    const lines = component.render(width);
    assert.ok(lines.some((line) => line.includes(expectedOld[1])));
    assert.ok(lines.some((line) => line.includes(expectedNew[1])));
  }
});

test("tabs, CJK, emoji, combining marks and tiny widths stay within terminal columns", () => {
  const component = view("-1 \tconst café = '你好 👋';\n+1 \tconst café = '再见 👩‍💻';");
  assert.equal(parseEditDiff("+1 \tvalue")[0].text, "   value");
  for (const width of [1, 2, 3, 4, 5, 8, 12, 25, 60, 119, 120, 121, 160]) {
    const lines = component.render(width);
    assert.ok(lines.every((line) => visibleWidth(line) <= width), `overflow at ${width}`);
    assert.ok(lines.every((line) => !line.includes("\t")));
  }
});

test("cached layouts rebuild on invalidation and syntax colors follow live theme changes", () => {
  const component = view("-1 const enabled = false;\n+1 const enabled = true;");
  const dark = component.render(140);
  const darkBackgrounds = backgroundCells(dark[1]);
  assert.equal(component.render(140), dark);
  component.invalidate();
  assert.notEqual(component.render(140), dark);
  assert.deepEqual(component.render(140), dark);
  setThemeInstance(getThemeByName("light"));
  try {
    const light = component.render(140);
    assert.notDeepEqual(light, dark);
    assert.notDeepEqual(backgroundCells(light[1]), darkBackgrounds);
    assert.deepEqual(backgroundCells(light[1]).slice(0, 68), Array(68).fill(diffPalette().remove));
    assert.ok(light.join("\n").includes(highlighter.highlight("const enabled = true;", "javascript", theme)[0]));
  } finally {
    setThemeInstance(getThemeByName("dark"));
  }
  assert.deepEqual(component.render(140), dark);
});

test("invalid native diff data fails explicitly instead of guessing another format", () => {
  assert.throws(() => parseEditDiff(undefined), /diff must be a string/);
  assert.throws(() => parseEditDiff("@@ -1 +1 @@"), /invalid numbered diff at line 1/);
  assert.throws(() => parseEditDiff("+0 invalid"), /invalid line number/);
  assert.throws(() => createEditDiff("+1 value", undefined, theme), /path must be a nonempty string/);
  for (const width of [1, 80, 140]) assert.deepEqual(view("").render(width), []);
});
