import { createRequire } from "node:module";
import { createHighlighter } from "shiki/bundle/full";
import { colorToHex, parseColor } from "@earendil-works/pi-tui";

const require = createRequire(import.meta.url);

const scopes = [
  ["syntaxComment", ["comment"]],
  ["syntaxKeyword", ["keyword", "storage"]],
  ["syntaxVariable", ["variable", "support.variable"]],
  ["syntaxString", ["string"]],
  ["syntaxNumber", ["constant.numeric", "constant.language", "constant.other"]],
  ["syntaxType", ["entity.name.type", "entity.name.class", "support.class", "support.type"]],
  ["syntaxFunction", ["entity.name.function", "support.function", "variable.function", "meta.function-call.generic.python"]],
  ["syntaxOperator", ["keyword.operator"]],
  ["syntaxPunctuation", ["punctuation"]],
  ["error", ["invalid"]],
];

function codeTheme(theme) {
  return {
    name: "pi-code",
    type: theme.appearance,
    colors: {
      "editor.foreground": colorToHex(theme.colors.text),
      "editor.background": colorToHex(theme.colors.toolPendingBg),
    },
    tokenColors: [
      { settings: { foreground: colorToHex(theme.colors.text), fontStyle: "" } },
      ...scopes.map(([token, scope]) => ({ scope, settings: { foreground: colorToHex(theme.colors[token]), fontStyle: "" } })),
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
