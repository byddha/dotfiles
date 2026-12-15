import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { after, before, test } from "node:test";
import { alias, importPkg, pkgRoot } from "./pi-runtime.mjs";

const { createCodeHighlighter } = await importPkg("lib/shiki.js");
const host = await import(pathToFileURL(alias["@earendil-works/pi-coding-agent"]));
const { colorToHex, stripTerminalSequences } = await import(pathToFileURL(alias["@earendil-works/pi-tui"]));
const { theme, getThemeByName, setThemeInstance } = await import(new URL("./modes/interactive/theme/theme.js", pathToFileURL(alias["@earendil-works/pi-coding-agent"])));
host.initTheme("dark", false);
let highlighter;
before(async () => { highlighter = await createCodeHighlighter(); });
after(() => highlighter?.dispose());

const python = 'def run(process):\n    process.send_signal(2)\n    content = path.read_text()\n    data = json.loads(content)\n    run(process)\n    print(data)';
const typescript = 'async function loadConfig(path: string) {\n  const content = await readFile(path, "utf8");\n  return JSON.parse(content);\n}\nawait client.run();';

test("Python function definitions, calls, methods and builtins use the function color", () => {
  const tokens = highlighter.tokenize(python, "python", theme).flat();
  const functionColor = colorToHex(theme.colors.syntaxFunction).toUpperCase();
  assert.notEqual(functionColor, colorToHex(theme.colors.text).toUpperCase());
  for (const name of ["read_text", "loads", "send_signal", "run", "print"]) {
    const matches = tokens.filter((token) => token.content === name);
    assert.ok(matches.length, `missing token ${name}`);
    assert.ok(matches.every((token) => token.color.toUpperCase() === functionColor), `wrong color for ${name}`);
  }
});

test("TypeScript function definitions, imported calls and methods use the function color", () => {
  const tokens = highlighter.tokenize(typescript, "typescript", theme).flat();
  const functionColor = colorToHex(theme.colors.syntaxFunction).toUpperCase();
  for (const name of ["loadConfig", "readFile", "parse", "run"]) {
    assert.ok(tokens.some((token) => token.content === name && token.color.toUpperCase() === functionColor), name);
  }
});

test("syntax categories retain the active Pi palette and do not italicize code blocks", () => {
  const tokens = highlighter.tokenize('def load():\n    return "settings.json", 3', "python", theme).flat();
  for (const [content, color] of [["def", "syntaxKeyword"], ["settings.json", "syntaxString"], ["3", "syntaxNumber"]]) {
    assert.ok(tokens.some((token) => token.content === content && token.color.toUpperCase() === colorToHex(theme.colors[color]).toUpperCase()), content);
  }
  assert.ok(tokens.every((token) => !(token.fontStyle & 1)));
});

test("grammars load synchronously on demand, including aliases and embedded languages", () => {
  for (const [lang, source] of [
    ["json", '{"enabled": true}'], ["rust", 'fn main() { println!("hello"); }'],
    ["tsx", 'const App = () => <span>Hello</span>;'], ["bash", 'echo "$HOME"'],
    ["html", '<script>console.log("hello")</script>'], ["hcl", 'variable "name" { type = string }'],
    ["markdown", '# Heading\n\nSome text.'], ["toml", 'enabled = true'],
  ]) {
    assert.equal(highlighter.highlight(source, lang, theme).map(stripTerminalSequences).join("\n"), source, lang);
  }
  assert.throws(() => highlighter.highlight("x", "no-such-language", theme), /not defined by "exports"|Cannot find/);
  assert.throws(() => highlighter.highlight("x", undefined, theme), /invalid language/);
});

test("tokenization and ANSI output preserve original source, whitespace and Unicode", () => {
  for (const [code, lang] of [[python, "python"], [typescript, "typescript"], ['def café():\n\treturn "你好 👩‍💻"\n', "python"], ["ordinary prose", "text"]]) {
    const tokens = highlighter.tokenize(code, lang, theme);
    assert.equal(tokens.map((line) => line.map((token) => token.content).join("")).join("\n"), code);
    assert.equal(highlighter.highlight(code, lang, theme).map(stripTerminalSequences).join("\n"), code);
  }
});

test("Shiki colors follow live Pi theme changes", () => {
  const code = "worker.run()";
  const dark = highlighter.highlight(code, "python", theme);
  setThemeInstance(getThemeByName("light"));
  try {
    assert.notDeepEqual(highlighter.highlight(code, "python", theme), dark);
    const call = highlighter.tokenize(code, "python", theme).flat().find((token) => token.content === "run");
    assert.equal(call.color.toUpperCase(), colorToHex(theme.colors.syntaxFunction).toUpperCase());
  } finally {
    setThemeInstance(getThemeByName("dark"));
  }
  assert.deepEqual(highlighter.highlight(code, "python", theme), dark);
});

test("disposal releases the highlighter and the obsolete preview files are removed", async () => {
  const temporary = await createCodeHighlighter();
  temporary.dispose();
  assert.throws(() => temporary.highlight("worker.run()", "python", theme), /disposed/);
  for (const path of ["extensions/shiki-preview.js", "lib/shiki-preview", "lib/shiki/samples.js", "tests/shiki-preview.test.mjs", "tests/shiki-preview-smoke.py"]) {
    assert.equal(existsSync(new URL(path, pkgRoot)), false, path);
  }
});
