import { keyText } from "@earendil-works/pi-coding-agent";
import { Text } from "@earendil-works/pi-tui";
import { SCANNER_FRAME_MS, scannerFrames } from "../lib/scanner.js";

const DURATION_ENTRY = "working-duration";
const TICK_MS = 1000;

const TOOL_LABELS = {
  bash: "Running bash",
  read: "Reading file",
  edit: "Editing file",
  write: "Writing file",
  grep: "Searching files",
  find: "Searching files",
  ls: "Listing files",
};

function formatElapsed(ms) {
  const total = Math.floor(ms / 1000);
  const seconds = String(total % 60).padStart(2, "0");
  const minutes = Math.floor(total / 60) % 60;
  const hours = Math.floor(total / 3600);
  if (total < 60) return `${total}s`;
  if (hours === 0) return `${minutes}m ${seconds}s`;
  return `${hours}h ${String(minutes).padStart(2, "0")}m ${seconds}s`;
}

export default function (pi) {
  let startedAt;
  let label;
  let timer;
  const runningTools = new Map();

  function render(ctx) {
    if (startedAt === undefined || !ctx.hasUI) return;
    const theme = ctx.ui.theme;
    const current = runningTools.size > 1 ? `Running ${runningTools.size} tools` : [...runningTools.values()][0] ?? label;
    const detail = `(${formatElapsed(Date.now() - startedAt)} · ${keyText("app.interrupt")} to interrupt)`;
    ctx.ui.setWorkingMessage(`${theme.fg("text", current)} ${theme.fg("dim", detail)}`);
  }

  function setLabel(next, ctx) {
    if (next === label) return;
    label = next;
    render(ctx);
  }

  function stop() {
    clearInterval(timer);
    timer = undefined;
    startedAt = undefined;
    runningTools.clear();
  }

  pi.registerEntryRenderer(DURATION_ENTRY, (entry, _options, theme) =>
    new Text(theme.fg("dim", `Worked for ${formatElapsed(entry.data.ms)}`), 1, 0));

  pi.on("agent_start", (_event, ctx) => {
    stop();
    startedAt = Date.now();
    label = "Thinking";
    if (!ctx.hasUI) return;
    ctx.ui.setWorkingIndicator({ frames: scannerFrames(ctx.ui.theme), intervalMs: SCANNER_FRAME_MS });
    render(ctx);
    timer = setInterval(() => render(ctx), TICK_MS);
  });

  pi.on("message_update", (event, ctx) => {
    const type = event.assistantMessageEvent?.type;
    if (type === "thinking_start") setLabel("Thinking", ctx);
    else if (type === "text_start") setLabel("Writing", ctx);
  });

  pi.on("provider_stream_event", (event, ctx) => {
    const data = event.data;
    if (data?.item?.type !== "web_search_call") return;
    if (data.type === "response.output_item.added") setLabel("Searching web", ctx);
    else if (data.type === "response.output_item.done") setLabel("Thinking", ctx);
  });

  pi.on("tool_execution_start", (event, ctx) => {
    runningTools.set(event.toolCallId, TOOL_LABELS[event.toolName] ?? `Running ${event.toolName}`);
    render(ctx);
  });

  pi.on("tool_execution_end", (event, ctx) => {
    runningTools.delete(event.toolCallId);
    if (runningTools.size === 0) label = "Thinking";
    render(ctx);
  });

  pi.on("agent_end", (_event, ctx) => {
    if (startedAt === undefined) return;
    const ms = Date.now() - startedAt;
    stop();
    pi.appendEntry(DURATION_ENTRY, { ms });
    if (ctx.hasUI) ctx.ui.setWorkingMessage();
  });

  pi.on("session_shutdown", stop);
}
