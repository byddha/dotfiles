import { homedir } from "node:os";
import { createEditDiff } from "../lib/edit-diff.js";
import { resolveEditTarget } from "../lib/editor-open.js";
import { patch } from "../lib/prototype-patch.js";
import { createCodeHighlighter } from "../lib/shiki.js";
import { terminalBackground } from "../lib/terminal.js";
import { compactToolState as STATE, isImageLine } from "../lib/transcript.js";
import { formatReadLineRange, ToolExecutionComponent, truncateToVisualLines } from "@earendil-works/pi-coding-agent";
import {
  Box, Container, mixColors, parseColor, replaceControlCharacters,
  sliceByColumn, truncateToWidth, visibleWidth,
} from "@earendil-works/pi-tui";

const OPEN = "↗ Open";
const bashDescription = { dark: parseColor("#FFE57F"), light: parseColor("#6E5100") };
const LABELS = {
  bash: "Bash", powershell: "PowerShell", read: "Read", write: "Write",
  edit: "Edit", ls: "List", find: "Find", grep: "Grep",
};
const backgrounds = new WeakMap();

function singleLine(text) {
  return replaceControlCharacters(text.replace(/[\r\n\t]+/g, " ")).trim();
}

function shortPath(path) {
  const home = homedir();
  return path === home ? "~" : path.startsWith(home + "/") ? "~" + path.slice(home.length) : path;
}

function argumentLabel(args, key, context) {
  const value = args?.[key];
  if (typeof value === "string") return value.trim() ? value : JSON.stringify(value);
  return context.argsComplete ? `[invalid ${key}: ${JSON.stringify(value)}]` : "…";
}

function toolTarget(name, args, context) {
  if (name === "bash" || name === "powershell") {
    if (typeof args?.description === "string" && args.description.trim()) return singleLine(args.description);
    return singleLine(argumentLabel(args, "command", context));
  }
  if (name === "find" || name === "grep") {
    const pattern = typeof args?.pattern === "string" ? JSON.stringify(args.pattern) : argumentLabel(args, "pattern", context);
    const path = args?.path === undefined ? "." : argumentLabel(args, "path", context);
    return singleLine(`${pattern} · ${shortPath(path)}`);
  }
  const path = name === "ls" && args?.path === undefined ? "." : argumentLabel(args, "path", context);
  const range = name === "read" ? formatReadLineRange(args?.offset, args?.limit).replace(":", " · ").replace("-", "–") : "";
  return singleLine(shortPath(path) + range);
}

export function middleEllipsis(text, width) {
  if (visibleWidth(text) <= width) return text;
  if (width < 4) return truncateToWidth(text, width, "…");
  const head = Math.floor((width - 1) / 3);
  const tail = width - head - 1;
  return truncateToWidth(text, head, "") + "…" + sliceByColumn(text, visibleWidth(text) - tail, tail, true);
}

function countLabel(count, singular, plural) {
  return `${count} ${count === 1 ? singular : plural}`;
}

function textOutput(result) {
  return result.content.filter((part) => part.type === "text").map((part) => part.text).join("\n");
}

export function resultSummary(name, args, result, isError) {
  const output = textOutput(result);
  if (isError) {
    const lines = output.trim().split("\n");
    const exit = /^Command exited with code (-?\d+)$/.exec(lines.at(-1));
    return { text: exit ? `exit code ${exit[1]}` : singleLine(lines[0]), color: "error" };
  }
  const details = result.details;
  if (details?.truncation?.truncated) return { text: "truncated", color: "warning" };
  for (const key of ["entryLimitReached", "resultLimitReached", "matchLimitReached"]) {
    if (details?.[key] !== undefined) return { text: `limit ${details[key]}`, color: "warning" };
  }
  if (details?.linesTruncated) return { text: "lines truncated", color: "warning" };
  if (details?.background_job) return { text: `${details.background_job} started`, color: "muted" };
  if (name === "edit" && typeof details?.diff === "string") {
    const lines = details.diff.split("\n");
    return {
      text: `+${lines.filter((line) => line.startsWith("+")).length} −${lines.filter((line) => line.startsWith("-")).length}`,
      color: "muted",
    };
  }
  if (name === "write" && typeof args?.content === "string") {
    const count = args.content.length === 0 ? 0 : args.content.split("\n").length - Number(args.content.endsWith("\n"));
    return { text: countLabel(count, "line", "lines"), color: "muted" };
  }
  if (name === "ls" || name === "find" || name === "grep") {
    const empty = output === "(empty directory)" || output === "No files found matching pattern" || output === "No matches found";
    if (name === "grep" && args?.context > 0 && !empty) return { text: "", color: "muted" };
    const count = empty ? 0 : output.trim() ? output.trimEnd().split("\n").length : 0;
    const units = name === "ls" ? ["entry", "entries"] : name === "find" ? ["file", "files"] : ["match", "matches"];
    return { text: countLabel(count, ...units), color: "muted" };
  }
  if (name === "read" && result.content.some((part) => part.type === "image")) return { text: "image", color: "muted" };
  return { text: "", color: "muted" };
}

function durationText(ms) {
  if (ms < 60_000) return `${(ms / 1000).toFixed(1)}s`;
  return `${Math.floor(ms / 60_000)}m ${Math.floor(ms / 1000) % 60}s`;
}

export function createToolClock() {
  const active = new Map();
  let enabled = false;
  let timer;
  return {
    enable() { enabled = true; },
    track(context) {
      if (!enabled) return;
      if (context.executionStarted && context.isPartial) {
        const previous = active.get(context.toolCallId);
        active.set(context.toolCallId, { started: previous ? previous.started : Date.now(), invalidate: context.invalidate });
      } else {
        active.delete(context.toolCallId);
      }
      if (active.size && !timer) timer = setInterval(() => {
        for (const { invalidate } of active.values()) invalidate();
      }, 1000);
      if (!active.size) {
        clearInterval(timer);
        timer = undefined;
      }
    },
    elapsed(context) {
      if (!context.isPartial) return context.durationMs;
      const entry = active.get(context.toolCallId);
      return entry ? Date.now() - entry.started : undefined;
    },
    dispose() {
      enabled = false;
      clearInterval(timer);
      timer = undefined;
      active.clear();
    },
  };
}

function surfaceColors(theme) {
  const colors = theme.colors;
  if (!backgrounds.has(colors)) {
    const terminal = terminalBackground();
    backgrounds.set(colors, {
      header: mixColors(terminal, colors.text, 0.09, "srgb"),
      body: mixColors(terminal, colors.text, 0.05, "srgb"),
    });
  }
  return backgrounds.get(colors);
}

function detailTheme(theme) {
  const background = surfaceColors(theme).body;
  return new Proxy(theme, {
    get(target, property) {
      if (property === "bg") return (token, text) => ["toolPendingBg", "toolSuccessBg", "toolErrorBg"].includes(token)
        ? theme.style(text, { bg: background }) : theme.bg(token, text);
      return Reflect.get(target, property);
    },
  });
}

function detailBox(component, theme, outputPad, visible = () => true) {
  const box = new Box(0, 0, (text) => theme.bg("toolSuccessBg", text));
  box.addChild(component);
  let padding;
  return {
    render(width) {
      if (!visible()) return [];
      const next = Math.min(outputPad + 1, Math.floor((width - 1) / 2));
      if (next !== padding) {
        padding = next;
        box.setPaddingX(padding);
      }
      return box.render(width);
    },
    invalidate() { box.invalidate(); },
    handleMouse(event) { return box.handleMouse(event); },
  };
}

function shellPreview(text, maxLines, keep, theme, context) {
  let cachedWidth;
  let cachedLines;
  return {
    render(width) {
      if (cachedLines && cachedWidth === width) return cachedLines;
      const { visualLines, skippedCount } = truncateToVisualLines(text, maxLines, width, 0, keep);
      const lines = visualLines.map((line) => theme.fg("toolOutput", truncateToWidth(line, width, "")));
      if (skippedCount) {
        const direction = keep === "start" ? "more command" : "earlier output";
        const key = context.keyText("app.tools.expand");
        const action = key ? `click / ${key}` : "click";
        const hidden = countLabel(skippedCount, `${direction} line`, `${direction} lines`);
        const hint = theme.fg("muted", truncateToWidth(`… ${action} · ${hidden}`, width, "…"));
        if (keep === "start") lines.push(hint);
        else lines.unshift(hint);
      }
      cachedWidth = width;
      cachedLines = lines;
      return lines;
    },
    invalidate() { cachedLines = undefined; },
  };
}

function shellDetails(name, context, state) {
  return (name === "bash" || name === "powershell")
    && (state.branch === undefined || state.branch === "└" || context.isPartial || context.isError);
}

function compactRow(name, args, theme, context, state, clock, actions) {
  let openX;
  return {
    render(width) {
      const pad = state.branch ? 0 : Math.min(context.outputPad, Math.floor((width - 1) / 2));
      const available = width - pad * 2;
      const running = context.isPartial;
      const status = context.isError ? "✕" : running ? context.executionStarted ? "●" : "○" : "✓";
      const statusColor = context.isError ? "error" : running && context.executionStarted ? "accent" : "dim";
      const detailed = context.expanded || state.alwaysExpanded || shellDetails(name, context, state);
      const arrow = theme.fg(detailed ? "accent" : "muted", detailed ? "▾" : "▸");
      const title = theme.style(LABELS[name], { fg: detailed ? "accent" : "toolTitle", bold: true });
      const prefix = `${arrow} ${theme.fg(statusColor, status)} ${title} `;
      const summary = running ? { text: "", color: "muted" } : state.summary;
      const elapsed = clock.elapsed(context);
      const duration = elapsed !== undefined && (running || name === "bash" || name === "powershell") ? durationText(elapsed) : "";
      const right = [summary.text, duration].filter(Boolean).join(" · ");
      const showOpen = !running && !context.isError && state.openTarget !== undefined
        && available >= visibleWidth(prefix) + visibleWidth(OPEN) + 2;
      const actionWidth = showOpen ? visibleWidth(OPEN) + 2 : 0;
      const mainWidth = available - actionWidth;
      const rightWidth = Math.min(visibleWidth(right), Math.max(0, Math.min(Math.floor(mainWidth / 2), mainWidth - visibleWidth(prefix) - 2)));
      const leftWidth = Math.max(0, mainWidth - visibleWidth(prefix) - (rightWidth ? rightWidth + 2 : 0));
      const target = toolTarget(name, args, context);
      const label = name === "bash" || name === "powershell"
        ? truncateToWidth(target, leftWidth, "…")
        : middleEllipsis(target, leftWidth);
      const left = prefix + (name === "bash" && typeof args?.description === "string" && args.description.trim()
        ? theme.style(label, { fg: bashDescription[theme.appearance], bold: true })
        : theme.fg(detailed ? "toolTitle" : "muted", label));
      const gap = " ".repeat(Math.max(0, mainWidth - visibleWidth(left) - rightWidth));
      const main = left + gap + theme.fg(summary.color, truncateToWidth(right, rightWidth, "…"));
      const line = truncateToWidth(main, mainWidth, "", true) + (showOpen ? "  " + theme.fg("accent", OPEN) : "");
      openX = showOpen ? width - pad - visibleWidth(OPEN) : undefined;
      return [state.branch ? line : theme.style(" ".repeat(pad) + line + " ".repeat(pad), { bg: surfaceColors(theme).header })];
    },
    invalidate() {},
    handleMouse(event) {
      if (event.shift || event.alt || event.ctrl || openX === undefined || event.y !== 0
        || event.x < openX || event.x >= openX + visibleWidth(OPEN) || !state.openTarget) return;
      const point = { x: event.screenX - event.x + openX + visibleWidth(OPEN), y: event.screenY };
      if (event.type === "move") {
        actions.hover({ x: event.screenX, y: event.screenY });
        return;
      }
      if (event.button !== "left" || !["press", "release", "click"].includes(event.type)) return;
      if (event.type === "click") actions.open(state.openTarget, point);
      return { handled: true, render: false };
    },
  };
}

export function createCompactRenderers(name, native, clock, highlighter, actions) {
  if (typeof native?.renderCall !== "function" || typeof native.renderResult !== "function") {
    throw new Error(`compact-tools: ${name} requires native call and result renderers`);
  }
  return {
    ...native,
    renderShell: "self",
    renderCall(args, theme, context) {
      clock.track(context);
      if (!context.state[STATE]) context.state[STATE] = { nativeState: {}, alwaysExpanded: name === "edit", summary: { text: "", color: "muted" } };
      const state = context.state[STATE];
      state.rail = (glyph) => theme.fg("muted", glyph);
      const container = new Container();
      container.addChild(compactRow(name, args, theme, context, state, clock, actions));
      const styled = detailTheme(theme);
      const shell = name === "bash" || name === "powershell";
      // Native edit call previews reread the file; only the result's diff describes a completed edit.
      if (name !== "edit" && context.expanded) {
        // The compact header owns timing so collapsing details cannot strand a native shell timer.
        const nativeContext = { ...context, state: state.nativeState, lastComponent: state.nativeCall,
          executionStarted: shell ? false : context.executionStarted };
        state.nativeCall = native.renderCall(args, styled, nativeContext);
        container.addChild(detailBox(state.nativeCall, styled, context.outputPad));
      } else if (shell) {
        const command = typeof args?.command === "string" ? args.command : argumentLabel(args, "command", context);
        const prompt = name === "powershell" ? "PS> " : "$ ";
        container.addChild(detailBox(shellPreview(prompt + command, 2, "start", theme, context), styled, context.outputPad,
          () => shellDetails(name, context, state)));
      }
      return container;
    },
    renderResult(result, options, theme, context) {
      const state = context.state[STATE];
      state.summary = resultSummary(name, context.args, result, context.isError);
      state.openTarget = undefined;
      const styled = detailTheme(theme);
      const expanded = options.expanded || state.alwaysExpanded;
      if (!expanded) {
        if (name !== "bash" && name !== "powershell") return new Container();
        return detailBox(shellPreview(textOutput(result).trimEnd(), 3, "end", theme, context), styled, context.outputPad,
          () => shellDetails(name, context, state));
      }
      if (name === "edit" && !context.isError && typeof result.details?.diff === "string") {
        const diff = result.details.diff;
        const path = context.args.path;
        if (state.diffText !== diff || state.diffPath !== path || state.diffHighlighter !== highlighter || state.diffCwd !== context.cwd) {
          state.editDiff = createEditDiff(diff, path, theme, highlighter);
          state.diffText = diff;
          state.diffPath = path;
          state.diffHighlighter = highlighter;
          state.diffCwd = context.cwd;
          state.diffTarget = state.editDiff.firstChangedLine === undefined ? undefined
            : resolveEditTarget(path, context.cwd, state.editDiff.firstChangedLine);
        }
        state.openTarget = state.diffTarget;
        return detailBox(state.editDiff, styled, context.outputPad);
      }
      const nativeContext = { ...context, expanded, outputPad: name === "edit" ? 0 : context.outputPad,
        state: state.nativeState, lastComponent: state.nativeResult };
      state.nativeResult = native.renderResult(result, { ...options, expanded }, styled, nativeContext);
      return detailBox(state.nativeResult, styled, context.outputPad);
    },
  };
}

// Pi's self-rendered tool shell adds a spacer outside the public renderer API.
export function installCompactSpacing() {
  return patch("compact-tools", ToolExecutionComponent.prototype, { replace: {
    render: (render) => function (width) {
      const state = this.rendererState[STATE];
      const inset = state?.branch && width > 1 ? 1 : 0;
      const lines = render.call(this, width - inset);
      if (!state || !lines.length) return lines;
      if (lines[0] !== "") throw new Error("compact-tools: expected the native tool shell's leading spacer");
      const content = lines.slice(1, this.expanded || state.alwaysExpanded ? undefined : this.selfRenderHeight + 1);
      if (!inset) return content;
      const { branch } = state;
      return content.map((line, i) => isImageLine(line) ? line
        : state.rail(i === 0 ? branch : branch === "└" ? " " : "│") + line);
    },
    handleMouse: (handleMouse) => function (event) {
      const state = this.rendererState[STATE];
      if (!state) return handleMouse.call(this, event);
      const inset = state.branch && event.width > 1 ? 1 : 0;
      const local = { ...event, x: event.x - inset, width: event.width - inset };
      if (state.alwaysExpanded) return this.callRendererComponent.handleMouse(local);
      return handleMouse.call(this, { ...local, y: event.y + 1 });
    },
  } });
}

// On /resume and /reload Pi renders the history before session_start, but only
// after awaiting extension factories, so Shiki is initialized here.
export default async function compactTools(pi) {
  const clock = createToolClock();
  const highlighter = await createCodeHighlighter();
  let dispose;
  const actions = {
    open: (target, point) => pi.events.emit("ui:edit-open", { target, point }),
    hover: (point) => pi.events.emit("ui:edit-hover", point),
  };
  pi.registerToolRenderer((name, next) => {
    const native = next();
    return Object.hasOwn(LABELS, name) ? createCompactRenderers(name, native, clock, highlighter, actions) : native;
  });
  pi.on("session_start", (_event, ctx) => {
    if (ctx.mode !== "tui") return;
    clock.enable();
    dispose?.();
    dispose = installCompactSpacing();
  });
  pi.on("session_shutdown", () => {
    dispose?.();
    dispose = undefined;
    clock.dispose();
    highlighter.dispose();
  });
}
