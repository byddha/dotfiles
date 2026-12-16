import { getLanguageFromPath } from "@earendil-works/pi-coding-agent";
import { backgroundAnsi, getTerminalColorMode, mixColors, parseColor, replaceControlCharacters, truncateToWidth, visibleWidth, wrapTextWithAnsi } from "@earendil-works/pi-tui";
import { terminalBackground } from "./terminal.js";

const SPLIT_WIDTH = 120;
const CHANGE_COLORS = {
  dark: {
    add: { marker: parseColor("#8AB4F8"), fill: parseColor("#041E49") },
    remove: { marker: parseColor("#F28B82"), fill: parseColor("#3C0000") },
  },
  light: {
    add: { marker: parseColor("#174EA6"), fill: parseColor("#D2E3FC") },
    remove: { marker: parseColor("#A12622"), fill: parseColor("#FCE8E6") },
  },
};

export function parseEditDiff(diff) {
  if (typeof diff !== "string") throw new TypeError("edit-diff: diff must be a string");
  if (diff === "") return [];
  let delta = 0;
  return diff.split("\n").map((line, index) => {
    if (/^ +\.\.\.$/.test(line)) return { type: "gap" };
    const match = /^([ +\-])(\s*\d+) (.*)$/.exec(line);
    if (!match) throw new Error(`edit-diff: invalid numbered diff at line ${index + 1}: ${JSON.stringify(line)}`);
    const [, prefix, number, source] = match;
    const value = Number(number);
    if (!Number.isSafeInteger(value) || value < 1) throw new Error(`edit-diff: invalid line number ${number}`);
    const text = replaceControlCharacters(source.replace(/\t/g, "   "));
    if (prefix === "-") {
      delta--;
      return { type: "remove", oldNumber: value, text };
    }
    if (prefix === "+") {
      delta++;
      return { type: "add", newNumber: value, text };
    }
    // Native context numbers belong to the old file; every preceding change contributes to the new offset.
    const newNumber = value + delta;
    if (!Number.isSafeInteger(newNumber) || newNumber < 1) throw new Error(`edit-diff: invalid new context line number ${newNumber}`);
    return { type: "context", oldNumber: value, newNumber, text };
  });
}

function highlightRows(rows, language, theme, highlighter) {
  let block = [];
  const highlightBlock = () => {
    for (const side of ["old", "new"]) {
      const entries = block.filter((row) => row[`${side}Number`] !== undefined);
      if (!entries.length) continue;
      const highlighted = highlighter.highlight(entries.map((row) => row.text).join("\n"), language === undefined ? "text" : language, theme).join("\n");
      const width = entries.reduce((maximum, row) => Math.max(maximum, visibleWidth(row.text)), 1);
      const lines = wrapTextWithAnsi(highlighted, width);
      if (lines.length !== entries.length) throw new Error("edit-diff: syntax highlighter changed the line count");
      for (let i = 0; i < entries.length; i++) entries[i][`${side}Code`] = lines[i];
    }
    block = [];
  };
  for (const row of rows) {
    if (row.type === "gap") highlightBlock();
    else block.push(row);
  }
  highlightBlock();
}

function splitRows(rows) {
  const paired = [];
  let index = 0;
  while (index < rows.length) {
    const row = rows[index];
    if (row.type === "gap") {
      paired.push({ gap: true });
      index++;
    } else if (row.type === "context") {
      paired.push({ left: row, right: row });
      index++;
    } else {
      const removed = [];
      const added = [];
      while (index < rows.length && ["remove", "add"].includes(rows[index].type)) {
        const change = rows[index++];
        (change.type === "remove" ? removed : added).push(change);
      }
      for (let i = 0; i < Math.max(removed.length, added.length); i++) paired.push({ left: removed[i], right: added[i] });
    }
  }
  return paired;
}

function padded(text, width) {
  const line = truncateToWidth(text, width, "");
  return line + " ".repeat(Math.max(0, width - visibleWidth(line)));
}

function diffColors(theme) {
  const mode = getTerminalColorMode();
  const body = mixColors(terminalBackground(), theme.colors.text, 0.05, "srgb");
  const change = ({ marker, fill }) => ({
    fg: marker,
    bg: backgroundAnsi(theme.appearance === "dark" ? fill : mixColors(body, fill, 0.9, "srgb"), mode),
  });
  const { add, remove } = CHANGE_COLORS[theme.appearance];
  return { body: backgroundAnsi(body, mode), remove: change(remove), add: change(add) };
}

function codeCell(row, side, width, digits, theme, palette) {
  if (!row) return [" ".repeat(width)];
  const change = palette[row.type];
  // The enclosing Box does not restore its background after resets inside a child.
  const shade = (line) => change
    ? change.bg + line.replace(/\x1b\[(?:0|49)?m/g, `$&${change.bg}`) + palette.body
    : line;
  const mark = row.type === "remove" ? "−" : row.type === "add" ? "+" : " ";
  const gutter = `${mark}${String(row[`${side}Number`]).padStart(digits)} `;
  const styledGutter = theme.style(gutter, { fg: change?.fg ?? "dim" });
  if (width <= gutter.length) return [shade(padded(styledGutter, width))];
  const contentWidth = width - gutter.length;
  const code = row[`${side}Code`];
  return wrapTextWithAnsi(code, contentWidth).map((line, index) => {
    const prefix = index === 0 ? styledGutter : " ".repeat(gutter.length);
    return shade(padded(prefix + truncateToWidth(line, contentWidth, ""), width));
  });
}

export function createEditDiff(diff, path, theme, highlighter) {
  if (typeof path !== "string" || !path) throw new TypeError(`edit-diff: path must be a nonempty string, received ${JSON.stringify(path)}`);
  if (typeof highlighter?.highlight !== "function") throw new TypeError("edit-diff: a Shiki highlighter is required");
  const rows = parseEditDiff(diff);
  const pairs = splitRows(rows);
  const firstChange = rows.find((row) => row.type === "add" || row.type === "remove");
  let digits = 1;
  for (const row of rows) {
    for (const number of [row.oldNumber, row.newNumber]) {
      if (number !== undefined) digits = Math.max(digits, String(number).length);
    }
  }
  const language = getLanguageFromPath(path);
  let colors;
  let palette;
  let cachedWidth;
  let cachedLines;
  return {
    firstChangedLine: firstChange === undefined ? undefined : firstChange.type === "add" ? firstChange.newNumber : firstChange.oldNumber,
    render(width) {
      if (!rows.length) return [];
      if (colors !== theme.colors) {
        colors = theme.colors;
        palette = diffColors(theme);
        highlightRows(rows, language, theme, highlighter);
        cachedLines = undefined;
      }
      if (cachedLines && cachedWidth === width) return cachedLines;
      const lines = [];
      if (width >= SPLIT_WIDTH) {
        const leftWidth = Math.floor((width - 3) / 2);
        const rightWidth = width - 3 - leftWidth;
        const separator = theme.fg("dim", " │ ");
        lines.push(padded(theme.style("Before", { fg: palette.remove.fg }), leftWidth) + separator
          + padded(theme.style("After", { fg: palette.add.fg }), rightWidth));
        for (const pair of pairs) {
          if (pair.gap) {
            lines.push(padded(theme.fg("dim", "…"), leftWidth) + separator + padded(theme.fg("dim", "…"), rightWidth));
            continue;
          }
          const left = codeCell(pair.left, "old", leftWidth, digits, theme, palette);
          const right = codeCell(pair.right, "new", rightWidth, digits, theme, palette);
          for (let i = 0; i < Math.max(left.length, right.length); i++) {
            const before = i < left.length ? left[i] : " ".repeat(leftWidth);
            const after = i < right.length ? right[i] : " ".repeat(rightWidth);
            lines.push(before + separator + after);
          }
        }
      } else {
        for (const row of rows) {
          if (row.type === "gap") lines.push(padded(theme.fg("dim", "…"), width));
          else lines.push(...codeCell(row, row.type === "remove" ? "old" : "new", width, digits, theme, palette));
        }
      }
      cachedWidth = width;
      cachedLines = lines;
      return lines;
    },
    invalidate() { cachedLines = undefined; },
  };
}
