import { createRequire } from "node:module";
import { createHighlighter } from "shiki/bundle/full";
import { colorToHex, parseColor } from "@earendil-works/pi-tui";

const require = createRequire(import.meta.url);

const palette = {
  dark: {
    keyword: "#FB8C00", string: "#B388FF", number: "#F6A8CC", type: "#00E5FF",
    function: "#FFE57F", operator: "#B7C7DA", punctuation: "#A4B1C2", comment: "#9AA0A6",
  },
  light: {
    keyword: "#9A4000", string: "#6339A3", number: "#993661", type: "#006270",
    function: "#6E5100", operator: "#415571", punctuation: "#515E70", comment: "#565D67",
  },
};

const scopes = [
  ["comment", ["comment"]],
  ["keyword", ["keyword", "storage"]],
  ["variable", ["variable", "support.variable"]],
  ["string", ["string", "punctuation.definition.string", "constant.other.placeholder.go", "constant.character.escape"]],
  ["number", ["constant.numeric", "constant.language", "constant.other"]],
  ["type", ["entity.name.type", "entity.name.class", "support.class", "support.type",
    "storage.type.boolean.go", "storage.type.byte.go", "storage.type.error.go", "storage.type.numeric.go",
    "storage.type.rune.go", "storage.type.string.go", "storage.type.uintptr.go"]],
  ["function", ["entity.name.function", "support.function", "variable.function", "meta.function-call.generic.python"]],
  ["operator", ["keyword.operator"]],
  ["punctuation", ["punctuation"]],
  ["invalid", ["invalid"]],
];

function codeTheme(theme) {
  const foreground = colorToHex(theme.colors.text);
  const colors = { ...palette[theme.appearance], variable: foreground, invalid: colorToHex(theme.colors.error) };
  return {
    name: "pi-code",
    type: theme.appearance,
    colors: {
      "editor.foreground": foreground,
      "editor.background": colorToHex(theme.colors.toolPendingBg),
    },
    tokenColors: [
      { settings: { foreground, fontStyle: "" } },
      ...scopes.map(([token, scope]) => ({ scope, settings: { foreground: colors[token], fontStyle: "" } })),
    ],
  };
}

export async function createCodeHighlighter() {
  let colors;
  let registration;
  const highlighter = await createHighlighter({ themes: [], langs: [] });
  const tokenize = (code, lang, theme) => {
    if (typeof lang !== "string" || !lang) throw new TypeError(`shiki: invalid language ${JSON.stringify(lang)}`);
    if (lang !== "text" && !highlighter.getLoadedLanguages().includes(lang)) {
      highlighter.loadLanguageSync(require(`shiki/langs/${lang}.mjs`).default);
    }
    if (colors !== theme.colors) {
      colors = theme.colors;
      registration = codeTheme(theme);
    }
    return highlighter.codeToTokens(code, { lang, theme: registration }).tokens;
  };
  return {
    tokenize,
    highlight(code, lang, theme) {
      if (lang === "text") return code.split("\n").map((line) => theme.fg("text", line));
      return tokenize(code, lang, theme).map((line) => line.map((token) => {
        if (typeof token.color !== "string") throw new Error(`shiki: token has no color: ${JSON.stringify(token.content)}`);
        return theme.style(token.content, {
          fg: parseColor(token.color),
          italic: Boolean(token.fontStyle & 1),
          bold: Boolean(token.fontStyle & 2),
          underline: Boolean(token.fontStyle & 4),
        });
      }).join(""));
    },
    dispose() { highlighter.dispose(); },
  };
}
