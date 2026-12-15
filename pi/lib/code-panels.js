import {
  Markdown, Marked, mixColors, replaceControlCharacters,
  stripTerminalSequences, truncateToWidth, visibleWidth, wrapTextWithAnsi,
} from "@earendil-works/pi-tui";
import { patch } from "./prototype-patch.js";
import { terminalBackground } from "./terminal.js";

const COPY = "Copy";
const parser = new Marked();
const backgrounds = new WeakMap();

export function codeBlocks(source) {
  const blocks = [];
  function visit(tokens) {
    for (const token of tokens) {
      if (token.type === "code") {
        const marker = /^(`{3,}|~{3,})/.exec(token.raw)?.[1];
        const lastLine = token.raw.split("\n").pop();
        const partialFence = marker && lastLine && lastLine.length < marker.length
          && lastLine === marker[0].repeat(lastLine.length);
        const code = partialFence ? token.text.slice(0, -lastLine.length).replace(/\n$/, "") : token.text;
        blocks.push({ code, language: token.lang });
      }
      if (token.tokens) visit(token.tokens);
      if (token.items) visit(token.items);
    }
  }
  visit(parser.lexer(source));
  return blocks;
}

function panelBackgrounds(theme) {
  const colors = theme.colors;
  if (!backgrounds.has(colors)) {
    const terminal = terminalBackground();
    backgrounds.set(colors, {
      body: mixColors(terminal, colors.text, 0.04, "srgb"),
      heading: mixColors(terminal, colors.text, 0.08, "srgb"),
    });
  }
  return backgrounds.get(colors);
}

export function renderCodePanel(token, width, markdownTheme, theme, highlightCache) {
  const info = (token.lang ?? "").trim();
  const language = info.split(/\s/, 1)[0];
  const filename = /(?:^|\s)(?:title|filename)=(?:"([^"]+)"|'([^']+)'|(\S+))/.exec(info);
  const title = filename ? `${filename[1] ?? filename[2] ?? filename[3]} · ${language}` : language;
  const padding = width >= 5 ? 2 : 0;
  const innerWidth = Math.max(1, width - padding * 2);
  const copyVisible = innerWidth >= COPY.length + 2;
  const label = truncateToWidth(replaceControlCharacters(title), Math.max(0, innerWidth - (copyVisible ? COPY.length + 1 : 0)), "…");
  const gap = " ".repeat(Math.max(0, innerWidth - visibleWidth(label) - (copyVisible ? COPY.length : 0)));
  const header = " ".repeat(padding) + theme.fg("muted", label) + gap
    + (copyVisible ? theme.fg("accent", COPY) : "") + " ".repeat(padding);
  const { body, heading } = panelBackgrounds(theme);
  const background = (line, color) => theme.style(line + " ".repeat(Math.max(0, width - visibleWidth(line))), { bg: color });
  const blank = background("", body);
  const lines = [background(header, heading), blank];
  const key = `${language}\0${token.text}`;
  let highlighted = highlightCache.get(key);
  if (!highlighted) {
    highlighted = markdownTheme.highlightCode
      ? markdownTheme.highlightCode(token.text, language || undefined)
      : token.text.split("\n").map((line) => markdownTheme.codeBlock(line));
    highlightCache.set(key, highlighted);
  }
  for (const line of highlighted) {
    for (const wrapped of wrapTextWithAnsi(line, innerWidth)) {
      lines.push(background(" ".repeat(padding) + truncateToWidth(wrapped, innerWidth, "") + " ".repeat(padding), body));
    }
  }
  lines.push(blank);
  return {
    lines,
    header: stripTerminalSequences(lines[0]),
    copyX: copyVisible ? width - padding - COPY.length : undefined,
    code: token.text,
    title,
  };
}

// Pi has no code-block layout hook; keep the renderer-specific patch reversible.
export function installCodePanels(getTheme, onCopy, onHover) {
  const pending = new WeakMap();
  const blockPanels = new WeakMap();
  const targets = new WeakMap();
  const rendered = new WeakMap();
  const building = new WeakMap();
  const seen = new WeakSet();
  const instances = new Set();

  const restore = patch("code-panels", Markdown.prototype, { replace: {
    renderToken: (renderToken) => function (token, width, nextTokenType, ...args) {
      if (token.type !== "code") return renderToken.call(this, token, width, nextTokenType, ...args);
      const panel = renderCodePanel(token, width, this.theme, getTheme(), this.blockHighlightedCode);
      pending.get(this).push(panel);
      return nextTokenType && nextTokenType !== "space" ? [...panel.lines, ""] : panel.lines;
    },
    renderBlock: (renderBlock) => function (block, ...args) {
      const panels = [];
      pending.set(this, panels);
      try {
        const result = renderBlock.call(this, block, ...args);
        const regions = [];
        let cursor = 0;
        for (const panel of panels) {
          const row = block.lines.findIndex((line, index) => index >= cursor && stripTerminalSequences(line).includes(panel.header));
          if (row < 0) throw new Error("code-panels: rendered code header was not found");
          const prefix = stripTerminalSequences(block.lines[row]).indexOf(panel.header);
          regions.push({ ...panel, x: panel.copyX === undefined ? undefined : prefix + panel.copyX, y: row });
          cursor = row + panel.lines.length;
        }
        blockPanels.set(block, regions);
        building.get(this).add(block);
        return result;
      } finally {
        pending.delete(this);
      }
    },
    render: (render) => function (width) {
      if (!seen.has(this)) {
        seen.add(this);
        instances.add(new WeakRef(this));
        this.invalidate();
      }
      const fresh = new Set();
      building.set(this, fresh);
      let lines;
      try {
        lines = render.call(this, width);
      } finally {
        building.delete(this);
      }
      if (rendered.get(this) === lines) return lines;
      rendered.set(this, lines);
      const candidates = new Map();
      const blocks = new Set([...(this.blocks?.deref()?.values() ?? []), ...fresh]);
      for (const block of blocks) {
        const regions = blockPanels.get(block);
        if (!regions?.length) continue;
        const first = block.lines[0];
        if (!candidates.has(first)) candidates.set(first, []);
        candidates.get(first).push({ block, regions });
      }
      const regions = [];
      for (let y = 0; y < lines.length; y++) {
        for (const { block, regions: local } of candidates.get(lines[y]) ?? []) {
          if (!block.lines.every((line, index) => lines[y + index] === line)) continue;
          regions.push(...local.map((region) => ({ ...region, y: y + region.y })));
          y += block.lines.length - 1;
          break;
        }
      }
      targets.set(this, regions.map((region, index) => ({ ...region, index })));
      return lines;
    },
  }, add: {
    handleMouse(event) {
      if (event.shift || event.alt || event.ctrl) return;
      const target = targets.get(this)?.find(({ x, y }) => event.y === y && event.x >= x && event.x < x + COPY.length);
      if (event.type === "move") {
        if (target) onHover({ x: event.screenX, y: event.screenY });
        return;
      }
      if (event.button !== "left" || !target || !["press", "release", "click"].includes(event.type)) return;
      if (event.type === "click") {
        const original = codeBlocks(this.text)[target.index];
        if (!original || original.code.replace(/\t/g, "   ") !== target.code) {
          throw new Error("code-panels: original code block was not found");
        }
        onCopy(original.code, { x: event.screenX - event.x + target.x + COPY.length, y: event.screenY });
      }
      return { handled: true, render: false };
    },
  } });
  return () => {
    for (const reference of instances) reference.deref()?.invalidate();
    instances.clear();
    restore();
  };
}
