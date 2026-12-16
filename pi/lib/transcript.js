import { AssistantMessageComponent, InteractiveMode, ToolExecutionComponent, UserMessageComponent } from "@earendil-works/pi-coding-agent";
import { Container, Spacer, truncateToWidth } from "@earendil-works/pi-tui";
import { patch } from "./prototype-patch.js";

export const compactToolState = Symbol.for("bida-pi/compact-tools");

export function isImageLine(line) {
  return line.includes("\x1b_G") || line.includes("\x1b]1337;File=");
}

function roleLabel(markdown, user, getTheme) {
  const role = user ? "❯" : "Pi";
  const label = markdown.paddingX ? role : `${role} `;
  const trim = user ? markdown.paddingY : 0;
  const gutter = (width) => width > label.length + markdown.paddingX * 2 ? label.length : 0;
  let cache;
  return {
    render(width) {
      const inset = gutter(width);
      const source = markdown.render(width - inset);
      const theme = getTheme();
      if (cache?.source === source && cache.theme === theme && cache.width === width) return cache.lines;
      const content = trim ? source.slice(trim, -trim) : source;
      const lines = content.map((line, i) => {
        if (isImageLine(line)) return line;
        const prefix = i === 0 ? theme.style(label, { fg: user ? "accent" : "success", bg: user ? "userMessageBg" : undefined, bold: true })
          : user ? theme.bg("userMessageBg", " ".repeat(inset)) : " ".repeat(inset);
        return truncateToWidth((inset ? prefix : "") + line, width, "");
      });
      cache = { source, theme, width, lines };
      return lines;
    },
    handleMouse(event) {
      const inset = gutter(event.width);
      if (event.x < inset) return;
      return markdown.handleMouse?.({ ...event, x: event.x - inset, width: event.width - inset,
        y: event.y + trim, height: event.height + trim * 2 });
    },
  };
}

function messageLayout(message, getTheme) {
  const labels = new WeakMap();
  const user = message instanceof UserMessageComponent;
  const withLabel = (run) => {
    const container = user ? message : message.contentContainer;
    const markdown = user ? container.children[0] : message.markdownSlots.find(({ kind }) => kind === "text")?.markdown;
    const index = container.children.indexOf(markdown);
    if (index < 0) return run();
    if (!labels.has(markdown)) labels.set(markdown, roleLabel(markdown, user, getTheme));
    container.children[index] = labels.get(markdown);
    try {
      return run();
    } finally {
      if (container.children[index] === labels.get(markdown)) container.children[index] = markdown;
    }
  };
  return {
    render: (width) => withLabel(() => message.render(width)),
    handleMouse: (event) => withLabel(() => message.handleMouse(event)),
  };
}

export function installTranscript(chat, getTheme) {
  const view = new Container();
  const messages = new WeakMap();
  const gap = new Spacer(1);
  let ruleCache;
  const rule = { render(width) {
    const theme = getTheme();
    if (!ruleCache || ruleCache.width !== width || ruleCache.theme !== theme) {
      ruleCache = { width, theme, lines: [theme.fg("borderMuted", "─".repeat(width))] };
    }
    return ruleCache.lines;
  } };
  return patch("transcript", chat, { replace: {
    render: () => function (width) {
      const children = [];
      let previousTurn = false;
      let afterUser = false;
      let run = [];
      const endRun = () => {
        for (const [index, state] of run.entries()) {
          state.branch = run.length < 2 ? undefined : index === 0 ? "┌" : index === run.length - 1 ? "└" : "├";
        }
        run = [];
      };
      for (const child of this.children) {
        const user = child instanceof UserMessageComponent;
        const assistant = child instanceof AssistantMessageComponent;
        if (assistant && child.contentContainer.children.length === 0) continue;
        const tool = child instanceof ToolExecutionComponent;
        const compact = tool && child.rendererState[compactToolState];
        if (compact) run.push(compact);
        else if (run.length) endRun();
        if (user) {
          if (previousTurn) {
            if (children.at(-1) instanceof Spacer) children.pop();
            children.push(rule);
          }
          afterUser = true;
        } else if (!(child instanceof Spacer)) {
          if (afterUser && compact && !(children.at(-1) instanceof Spacer)) children.push(gap);
          afterUser = false;
        }
        if (user || assistant || tool) previousTurn = true;
        if (user || assistant) {
          if (!messages.has(child)) messages.set(child, messageLayout(child, getTheme));
          children.push(messages.get(child));
        } else {
          children.push(child);
        }
      }
      endRun();
      view.children = children;
      return view.render(width);
    },
    handleMouse: () => (event) => view.handleMouse(event),
  } });
}

export function bindInteractiveLayout(setEditor, onBind) {
  // The extension editor callback gets the renderer, not InteractiveMode's layout.
  const restore = patch("tui-chrome", InteractiveMode.prototype, { replace: {
    setCustomEditorComponent: (set) => function (...args) {
      onBind(this.chatContainer, this.fullscreenLayoutRoot, this.editorContainer);
      return set.apply(this, args);
    },
  } });
  try {
    return setEditor();
  } finally {
    restore();
  }
}
