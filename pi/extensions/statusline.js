import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { promisify } from "node:util";
import { colorToRgb, stripTerminalSequences, truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";

const runFile = promisify(execFile);
const USAGE_URL = "https://chatgpt.com/backend-api/wham/usage";
const clean = value => stripTerminalSequences(String(value ?? "")).replace(/[\x00-\x1f\x7f-\x9f]/g, " ").trim();
const duration = seconds => seconds >= 86400 ? `${Math.round(seconds / 86400)}d` : `${+(seconds / 3600).toFixed(1)}h`;
const tokens = value => value < 1000 ? String(value) : value < 1e6
  ? `${+(value / 1000).toFixed(1)}k` : `${+(value / 1e6).toFixed(1)}m`;

export function sessionCost(entries) {
  let total = 0;
  for (const entry of entries) {
    const usage = entry.type === "message"
      ? ["assistant", "toolResult"].includes(entry.message.role) ? entry.message.usage : undefined
      : ["usage", "compaction", "branch_summary"].includes(entry.type) ? entry.usage : undefined;
    if (Number.isFinite(usage?.cost?.total)) total += usage.cost.total;
  }
  return total;
}

export function quotaWindows(json, now = Date.now()) {
  return normalizeWindows([json?.rate_limit?.primary_window, json?.rate_limit?.secondary_window], now);
}

function normalizeWindows(windows, now) {
  return windows
    .filter(w => Number.isFinite(w?.used_percent) && w.used_percent >= 0 && w.used_percent <= 100
      && Number.isFinite(w.limit_window_seconds) && w.limit_window_seconds > 0)
    .map(w => ({
      seconds: w.limit_window_seconds,
      remaining: 100 - w.used_percent,
      reset: Number.isFinite(w.reset_at) ? w.reset_at * 1000
        : Number.isFinite(w.reset_after_seconds) ? now + w.reset_after_seconds * 1000 : undefined,
    })).sort((a, b) => a.seconds - b.seconds);
}

export function appQuotaWindows(json, clientId, now = Date.now()) {
  const matches = Array.isArray(json?.items) ? json.items.filter(item => item?.id === clientId) : [];
  if (!clientId || matches.length !== 1 || !Array.isArray(matches[0].windows)) {
    throw new Error("The Codex account does not contain exactly one registration for the active Pi app.");
  }
  const windows = normalizeWindows(matches[0].windows, now);
  if (!windows.length) throw new Error("No Pi app limits were returned.");
  return windows;
}

function tokenClaims(token) {
  try { return JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8")); }
  catch { return {}; }
}

async function codexCompanion(ctx) {
  const model = ctx.modelRegistry.getAll().find(item => item.provider === "openai-codex");
  if (model && ctx.modelRegistry.isUsingOAuth(model)) {
    const resolved = await ctx.modelRegistry.getApiKeyAndHeaders(model);
    const endpoint = resolved.baseUrl ?? model.baseUrl;
    if (resolved.ok && endpoint && new URL(endpoint).origin === "https://chatgpt.com") return resolved.apiKey;
  }
  // Read the existing CLI login; never copy, change, or refresh its credentials.
  const path = join(process.env.CODEX_HOME || join(homedir(), ".codex"), "auth.json");
  try {
    const auth = JSON.parse(await readFile(path, "utf8"));
    return auth.tokens?.access_token;
  } catch { return undefined; }
}

function subscription(ctx) {
  return Boolean(ctx.model && ctx.modelRegistry.isUsingOAuth(ctx.model)
    && ctx.modelRegistry.getProvider(ctx.model.provider)?.auth?.oauth?.isSubscription);
}

// Select contrasting text from the active theme, rather than fixed RGB values.
function ink(theme, background) {
  const luminance = color => {
    const { r, g, b } = colorToRgb(color);
    const linear = v => v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4;
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b);
  };
  const base = luminance(background);
  const contrast = color => { const value = luminance(color); return (Math.max(base, value) + 0.05) / (Math.min(base, value) + 0.05); };
  return contrast(theme.colors.text) >= contrast(theme.colors.userMessageBg)
    ? theme.colors.text : theme.colors.userMessageBg;
}

export function powerline(segments, width, theme) {
  if (width < 4) return [truncateToWidth(segments.map(s => s.text).join(" "), width, "")];
  const rows = [];
  let row = [];
  let used = 0;
  const flush = () => {
    if (!row.length) return;
    rows.push(row.map((s, index) => theme.style(` ${s.text} `, { bg: s.bg, fg: ink(theme, s.bg) })
      + theme.style("", { fg: s.bg, ...(row[index + 1] ? { bg: row[index + 1].bg } : {}) })).join(""));
    row = []; used = 0;
  };
  for (const segment of segments) {
    const text = truncateToWidth(clean(segment.text), width - 3, "…");
    const size = visibleWidth(text) + 3;
    if (used + size > width) flush();
    row.push({ text, bg: segment.bg }); used += size;
  }
  flush();
  return rows;
}

// pi-automode publishes "AM ● a:N d:N ca:N cd:N" ("○" when off), as documented in its README.
export function automodeState(status) {
  const match = /^AM\s+([●○])(?:.*?\bd:(\d+))?/.exec(clean(status));
  return match ? { enabled: match[1] === "●", denied: Number(match[2] ?? 0) } : undefined;
}

// Unlike Claude Code, turning auto mode off here removes all checks, so "off" gets the warning color.
export function automodeLine(state, theme) {
  const denied = state.denied ? ` · ${state.denied} denied` : "";
  const label = state.enabled
    ? theme.fg("success", `⏵⏵ auto mode · guarded${denied}`)
    : theme.fg("warning", `⚠ yolo mode · unguarded${denied}`);
  return label + theme.fg("dim", " (shift+tab to toggle)");
}

export function createStatusline(pi, ctx, tui, initialTheme, footerData) {
  const lifetime = new AbortController();
  let live = true;
  let git = { cwd: "", dirty: false, added: 0, removed: 0 };
  let gitBusy = false;
  let quotaWork;
  let quota = [];
  let quotaError = "Reading quota…";
  let quotaProvider;
  let lastQuota = 0;
  let costKey;
  let cost = 0;
  let automodeRow;
  const cwd = () => ctx.sessionManager.getCwd();
  const repaint = () => { if (live) tui.requestRender(); };

  async function refreshGit() {
    if (gitBusy || !live) return;
    gitBusy = true;
    const directory = cwd();
    const options = { cwd: directory, timeout: 3000, maxBuffer: 256 * 1024, signal: lifetime.signal };
    const args = ["--no-optional-locks", "-c", "core.fsmonitor=false"];
    try {
      const [status, diff] = await Promise.all([
        runFile("git", [...args, "status", "--porcelain=v1", "--untracked-files=normal"], options),
        runFile("git", [...args, "diff", "--no-ext-diff", "--shortstat", "HEAD", "--"], options).catch(() => ({ stdout: "" })),
      ]);
      if (live && directory === cwd()) git = {
        cwd: directory, dirty: Boolean(status.stdout.trim()),
        added: Number(/(\d+) insertion/.exec(diff.stdout)?.[1] ?? 0),
        removed: Number(/(\d+) deletion/.exec(diff.stdout)?.[1] ?? 0),
      };
    } catch { if (live) git = { cwd: directory, dirty: false, added: 0, removed: 0 }; }
    finally { gitBusy = false; repaint(); }
  }

  function refreshQuota(force = false) {
    if (quotaWork) return quotaWork;
    quotaWork = pollQuota(force).finally(() => { quotaWork = undefined; });
    return quotaWork;
  }

  async function pollQuota(force) {
    const model = ctx.model;
    if (!live || !subscription(ctx) || !["openai", "openai-codex"].includes(model?.provider)) return;
    if (quotaProvider !== model.provider) { quota = []; quotaProvider = model.provider; lastQuota = 0; }
    if (!force && Date.now() - lastQuota < 60_000) return;
    lastQuota = Date.now();
    try {
      const auth = await ctx.modelRegistry.getApiKeyAndHeaders(model);
      if (!live || ctx.model?.provider !== model.provider) return;
      if (!auth.ok || !auth.apiKey) throw new Error("The active login is not available for reading quota.");
      const endpoint = auth.baseUrl ?? model.baseUrl ?? ctx.modelRegistry.getProvider(model.provider)?.baseUrl;
      if (!endpoint || !["https://api.openai.com", "https://chatgpt.com"].includes(new URL(endpoint).origin)) {
        throw new Error("Quota can only be read from official OpenAI endpoints.");
      }
      const active = tokenClaims(auth.apiKey);
      const clientId = model.provider === "openai" ? active.client_id : undefined;
      if (model.provider === "openai" && (typeof clientId !== "string" || !/^oaiapp_[\w-]+$/.test(clientId))) {
        throw new Error("The OpenAI login does not include an app registration.");
      }
      const token = clientId ? await codexCompanion(ctx) : auth.apiKey;
      const claims = tokenClaims(token ?? "");
      const account = claims["https://api.openai.com/auth"]?.chatgpt_account_id;
      if (typeof account !== "string" || !account) {
        throw new Error("Run /login openai-codex with the same account; it is only used to read quota.");
      }
      if (Number.isFinite(claims.exp) && claims.exp * 1000 <= Date.now()) {
        throw new Error("The Codex login used for quota has expired. Sign in again in Codex or run /login openai-codex in Pi.");
      }
      const signal = AbortSignal.any([lifetime.signal, AbortSignal.timeout(5000)]);
      const get = async suffix => {
        const response = await fetch(USAGE_URL + suffix, {
          headers: { Authorization: `Bearer ${token}`, "ChatGPT-Account-Id": account },
          redirect: "error", signal,
        });
        if (!response.ok) throw new Error(`Quota request failed (HTTP ${response.status}). Check the Codex login.`);
        return response.json();
      };
      const [plan, apps] = await Promise.all([get(""), clientId ? get("/chatpass/apps") : undefined]);
      const now = Date.now();
      // Exact registration match binds this account/workspace to the active Pi
      // login. Never fall back to an unrelated Codex account's plan numbers.
      const appWindows = clientId ? appQuotaWindows(apps, clientId, now) : [];
      const planWindows = quotaWindows(plan, now);
      if (!planWindows.length) throw new Error("No plan limits were returned.");
      if (live && ctx.model?.provider === model.provider) {
        quota = [...planWindows.map(w => ({ ...w, scope: "Plan" })), ...appWindows.map(w => ({ ...w, scope: "Pi" }))];
        quotaError = "";
      }
    } catch (error) {
      if (live && ctx.model?.provider === model.provider) {
        quota = [];
        quotaError = error instanceof Error ? error.message : "Quota could not be read.";
      }
    }
    finally { repaint(); }
  }

  const refresh = () => { void refreshGit(); void refreshQuota(); repaint(); };
  const unsubscribe = footerData.onBranchChange(refresh);
  const timer = setInterval(refresh, 30_000);
  timer.unref?.();
  refresh();

  return {
    refresh,
    async usage() {
      await refreshQuota(true);
      if (!subscription(ctx)) return "The active model uses the API; the status bar shows the estimated session cost.";
      if (quotaError) return quotaError;
      return quota.map(w => `${w.scope} · ${duration(w.seconds)}: ${Math.round(w.remaining)}% remaining${w.reset ? ` · reset ${new Date(w.reset).toLocaleString()}` : ""}`).join("\n");
    },
    invalidate() {},
    dispose() {
      live = false; lifetime.abort(); clearInterval(timer); unsubscribe();
    },
    render(width) {
      const theme = ctx.ui.theme ?? initialTheme;
      const model = ctx.model;
      const context = ctx.getContextUsage();
      const level = pi.getThinkingLevel();
      const segments = [`Model: ${model?.name ?? model?.id ?? "—"}${model?.reasoning ? ` · ${level}` : ""}`];
      segments.push(context?.tokens == null ? "Ctx: —"
        : `Ctx: ${tokens(context.tokens)} · ${context.percent == null ? "—" : `${Math.round(context.percent)}%`}`);
      if (subscription(ctx)) {
        // Pi app limits are still read and verified, but only shown by /usage.
        const windows = (quotaProvider === model?.provider ? quota : [])
          .filter(w => w.scope === "Plan" && (!w.reset || w.reset > Date.now()));
        segments.push(windows.length
          ? windows.map(w => `${duration(w.seconds)}: ${Math.round(w.remaining)}%`).join(" · ")
          : "Quota: /usage");
      } else {
        const manager = ctx.sessionManager;
        const key = `${manager.getSessionId()}:${manager.getEntryCount()}`;
        if (key !== costKey) { cost = sessionCost(manager.getEntries()); costKey = key; }
        segments.push(`API: ~$${cost.toFixed(3)}`);
      }
      const directory = cwd();
      const branch = footerData.getGitBranch();
      const currentGit = git.cwd === directory ? git : {};
      const diff = currentGit.added || currentGit.removed ? ` +${currentGit.added} −${currentGit.removed}` : "";
      segments.push(branch ? ` ${branch}${currentGit.dirty ? "*" : ""}${diff}` : basename(directory) || directory);
      const backgrounds = [theme.colors.accent, theme.colors.selectedBg];
      const rows = powerline(segments.map((text, i) => ({ text, bg: backgrounds[i % 2] })), width, theme);
      const statusMap = footerData.getExtensionStatuses();
      const automode = automodeState(statusMap.get("pi-automode"));
      automodeRow = automode ? rows.length : undefined;
      if (automode) rows.push(truncateToWidth(automodeLine(automode, theme), width, "…"));
      const statuses = [...statusMap].filter(([key]) => !(automode && key === "pi-automode"))
        .map(([, value]) => clean(value)).filter(Boolean);
      if (statuses.length) rows.push(theme.fg("dim", truncateToWidth(statuses.join(" · "), width, "…")));
      return rows;
    },
    automode: () => automodeState(footerData.getExtensionStatuses().get("pi-automode")),
    // Pi enables mouse reporting only in fullscreen mode, so clicks arrive only there.
    handleMouse(event) {
      if (event.type !== "click" || event.button !== "left" || event.y !== automodeRow) return undefined;
      pi.sendUserMessage("/automode denials", { expandPromptTemplates: true });
      return { handled: true };
    },
  };
}

export default function statusline(pi) {
  let footer;
  pi.on("session_start", (_event, ctx) => {
    if (ctx.mode !== "tui") return;
    ctx.ui.setFooter((tui, theme, data) => (footer = createStatusline(pi, ctx, tui, theme, data)));
  });
  pi.on("model_select", () => footer?.refresh());
  pi.on("agent_end", () => footer?.refresh());
  pi.registerShortcut("shift+tab", {
    description: "Toggle pi-automode (guarded / yolo)",
    handler: async ctx => {
      const state = footer?.automode();
      // Without pi-automode the command would be sent to the model as a plain prompt.
      if (!state) return ctx.ui.notify("pi-automode is not loaded.", "warning");
      pi.sendUserMessage(state.enabled ? "/automode off" : "/automode on", { expandPromptTemplates: true });
    },
  });
  pi.registerCommand("usage", {
    description: "Show plan and Pi app quota, including reset times",
    handler: async (_args, ctx) => {
      if (footer) ctx.ui.notify(await footer.usage(), "info");
    },
  });
}
