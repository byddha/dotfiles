import { createWriteStream, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { finished } from "node:stream/promises";
import { StringDecoder } from "node:string_decoder";
import { createBashToolDefinition, createLocalBashOperations } from "@earendil-works/pi-coding-agent";
import { stripTerminalSequences } from "@earendil-works/pi-tui";
import { Type } from "typebox";

const JOB_MESSAGE = "background-job";
const LOOP_MESSAGE = "background-loop";
const LOOP_STATE = "background-loops";
const TAIL_LINES = 40;
const MAX_LINE = 2000;
const MAX_PARTIAL = 64 * 1024;
const MAX_LOG_BACKLOG = 16 * 1024 * 1024;
const MINUTE = 60_000;
const DAY = 24 * 60 * MINUTE;
const UNITS = { s: 1000, m: MINUTE, h: 60 * MINUTE, d: DAY };
const MIN_INTERVAL = 30_000;
const MAX_INTERVAL = 7 * DAY;
const LOOP_TTL = 7 * DAY;
const MAX_LOOPS = 20;
const MAX_LOOP_PROMPT = 8000;
const MAX_DESCRIPTION = 60;
const MAX_RUN_OUTPUT = 16 * 1024;
const MAX_REPORTED_OUTPUT = 4000;
const MAX_HELD_REPORTS = 5;
const MAX_RUN_TIMEOUT = 10 * MINUTE;
// Node timers do not count time the machine spends asleep, so loops re-check the wall clock this often.
const LOOP_RECHECK = 30_000;
// Jobs started in one run report together; one that is still running after this stops holding the rest back.
const BATCH_HOLD = 2 * MINUTE;

function parseInterval(text) {
  const match = /^(\d+)([smhd])$/.exec(text.trim());
  if (!match) throw new Error(`Invalid interval "${text}": use a whole number followed by s, m, h or d, such as 30m.`);
  const ms = Number(match[1]) * UNITS[match[2]];
  if (ms < MIN_INTERVAL) throw new Error(`Interval "${text}" is shorter than the 30s minimum.`);
  if (ms > MAX_INTERVAL) throw new Error(`Interval "${text}" is longer than the 7d maximum.`);
  return ms;
}

function formatDuration(ms) {
  const total = Math.max(0, Math.round(ms / 1000));
  const d = Math.floor(total / 86400);
  const h = Math.floor(total / 3600) % 24;
  const m = Math.floor(total / 60) % 60;
  const s = total % 60;
  if (d) return `${d}d${h ? ` ${h}h` : ""}`;
  if (h) return `${h}h${m ? ` ${m}m` : ""}`;
  if (m) return `${m}m${s ? ` ${s}s` : ""}`;
  return `${s}s`;
}

function firstLine(value) {
  const line = value.split("\n").find((part) => part.trim()) ?? "";
  return line.trim();
}

function requireDescription(value, what) {
  if (typeof value !== "string" || !value.trim()) throw new Error(`${what} needs a description: a short label (2 to 6 words) shown to the user.`);
  if (value.trim().length > MAX_DESCRIPTION) throw new Error(`Description "${value}" is longer than ${MAX_DESCRIPTION} characters.`);
  return value.trim();
}

// A bare \r redraws a line (progress bars); only the last drawn state is kept.
function lastStates(output) {
  return output.split("\n").map((line) => line.split("\r").filter(Boolean).at(-1) ?? "").join("\n");
}

function text(value) {
  return { content: [{ type: "text", text: value }], details: {} };
}

export default function (pi) {
  const jobs = new Map();
  const loops = new Map();
  const batches = new Map();
  let jobSeq = 0;
  let loopSeq = 0;
  let runSeq = 0;
  let logDir;
  let session;
  let shuttingDown = false;
  let lastPersisted;

  // Delivered after the current run settles, so a notification never cuts into a turn in progress.
  function notify(customType, content, details) {
    pi.sendMessage({ customType, content, display: true, details }, { triggerTurn: true, deliverAs: "followUp" });
  }

  function jobLine(job) {
    const elapsed = formatDuration((job.endedAt ?? Date.now()) - job.startedAt);
    const state = job.status === "running" ? "running" : `${job.status}${job.exitCode === undefined ? "" : ` (exit ${job.exitCode})`}`;
    return `${job.id} · ${job.description} · ${state} · ${elapsed} · ${job.command}`;
  }

  function jobTail(job, lines) {
    const current = job.partial || job.shown;
    const tail = [...job.tail, ...(current ? [current.slice(0, MAX_LINE)] : [])].slice(-lines);
    return tail.length ? tail.join("\n") : "(no output yet)";
  }

  function match(job, line) {
    if (!job.pattern || job.matched || !job.pattern.test(line)) return;
    job.matched = true;
    const shown = line.length > MAX_LINE ? `${line.slice(0, MAX_LINE)}…` : line;
    if (!shuttingDown) notify(JOB_MESSAGE, `Background job ${job.id} (${job.command}) printed a line matching /${job.pattern.source}/ and is still running:\n${shown}`, { id: job.id });
  }

  // A bare \r redraws the line (progress bars): every drawn state is matched, only the last is kept.
  function pushLine(job, line) {
    const states = line.split("\r").filter(Boolean);
    for (const state of states) match(job, state);
    const last = states.at(-1) ?? "";
    job.tail.push(last.length > MAX_LINE ? `${last.slice(0, MAX_LINE)}…` : last);
    if (job.tail.length > TAIL_LINES) job.tail.shift();
  }

  // Completions of jobs started in the same run are delivered as one message once that run has settled
  // and all of them have ended, or when one fails, or BATCH_HOLD after the first one ended.
  function batchRunning(run) {
    return [...jobs.values()].some((job) => job.run === run && job.status === "running");
  }

  function settleBatch(run) {
    const batch = batches.get(run);
    if (!batch.closed || batchRunning(run)) return;
    deliverBatch(batch);
    batches.delete(run);
  }

  function deliverBatch(batch) {
    clearTimeout(batch.timer);
    batch.timer = undefined;
    if (!batch.ready.length) return;
    const content = batch.ready.join("\n\n");
    batch.ready = [];
    notify(JOB_MESSAGE, content, { ids: batch.readyIds.splice(0) });
  }

  function queueCompletion(job, content, failed) {
    const batch = batches.get(job.run);
    batch.ready.push(content);
    batch.readyIds.push(job.id);
    if (batch.closed && !batchRunning(job.run)) settleBatch(job.run);
    else if (failed) deliverBatch(batch);
    else batch.timer ??= setTimeout(() => {
      try {
        deliverBatch(batch);
      } catch (error) {
        report(error);
      }
    }, BATCH_HOLD);
  }

  // Stops the job when its log cannot be written, so it never runs without the record it promises.
  function failLog(job, error) {
    if (job.logError) return;
    job.logError = error;
    if (job.status === "running") job.controller.abort();
  }

  // Timer and process callbacks have no caller to throw to, so failures are shown to the user instead.
  function report(error) {
    if (shuttingDown) return;
    if (session?.hasUI) session.ui.notify(`background extension: ${error.message}`, "error");
    else console.error(`background extension: ${error.stack}`);
  }

  async function finishJob(job, status, exitCode, error) {
    const rest = (job.partialTruncated ? job.partial : job.partial + stripTerminalSequences(job.decoder.end())) || job.shown;
    job.partial = "";
    if (rest) pushLine(job, rest);
    job.log.end();
    try {
      await finished(job.log);
    } catch (logError) {
      job.logError ??= logError;
    }
    job.status = job.logError ? "failed" : status;
    job.exitCode = exitCode;
    job.endedAt = Date.now();
    if (shuttingDown) return;
    if (job.killedByTool && !job.logError) {
      settleBatch(job.run);
      return;
    }
    const outcome = job.logError
      ? `was stopped because its log ${job.logPath} could not be written: ${job.logError.message}`
      : error ? `failed to run: ${error.message}` : `exited with code ${exitCode}`;
    const content = `Background job ${job.id} (${job.command}) ${outcome} after ${formatDuration(job.endedAt - job.startedAt)}.\nLast output:\n${jobTail(job, 20)}\nFull log: ${job.logPath}`;
    queueCompletion(job, content, job.status !== "done");
  }

  function startJob(command, description, spawn, notifyOn) {
    const pattern = notifyOn === undefined ? undefined : new RegExp(notifyOn);
    const id = `bg${++jobSeq}`;
    logDir ??= mkdtempSync(join(tmpdir(), "pi-background-"));
    const logPath = join(logDir, `${id}.log`);
    if (!batches.has(runSeq)) batches.set(runSeq, { ready: [], readyIds: [], timer: undefined, closed: false });
    const job = {
      id, command, description, logPath, pattern,
      cwd: spawn.cwd,
      run: runSeq,
      log: createWriteStream(logPath, { flags: "wx", mode: 0o600 }),
      decoder: new StringDecoder("utf8"),
      controller: new AbortController(),
      startedAt: Date.now(),
      status: "running",
      tail: [],
      partial: "",
      matched: false,
    };
    jobs.set(id, job);
    job.log.on("error", (error) => failLog(job, error));

    const onData = (data) => {
      if (job.logError) return;
      job.log.write(data);
      if (job.log.writableLength > MAX_LOG_BACKLOG) {
        failLog(job, new Error(`more than ${MAX_LOG_BACKLOG} bytes of output were waiting to be written`));
        return;
      }
      // Colour and cursor codes never reach the model or notify_on; a code split across two chunks
      // can slip through, which only affects how that one line reads.
      let chunk = stripTerminalSequences(job.decoder.write(data));
      // A line longer than MAX_PARTIAL keeps its first MAX_PARTIAL characters and drops the rest up to
      // its newline, so notify_on sees a true prefix and never a spliced line.
      if (job.partialTruncated) {
        const newline = chunk.indexOf("\n");
        if (newline === -1) return;
        chunk = chunk.slice(newline);
        job.partialTruncated = false;
      }
      const lines = (job.partial + chunk).split("\n");
      job.partial = lines.pop();
      // A redraw that ended with \r stays the shown state until new text or the newline arrives.
      if (lines.length && !lines[0].replaceAll("\r", "") && job.shown) lines[0] = job.shown;
      if (lines.length) job.shown = undefined;
      for (const line of lines) pushLine(job, line);
      if (job.partial.includes("\r")) {
        const states = job.partial.split("\r");
        job.partial = states.pop();
        const drawn = states.filter(Boolean);
        for (const state of drawn) match(job, state);
        if (drawn.length) job.shown = drawn.at(-1);
      }
      if (job.partial.length > MAX_PARTIAL) {
        job.partial = job.partial.slice(0, MAX_PARTIAL);
        job.partialTruncated = true;
      }
    };

    const ops = createLocalBashOperations({ shellPath: pi.getSettings().shellPath });
    // Python buffers stdout when it is not a terminal, which would hide output until the job exits.
    const env = { ...spawn.env, PYTHONUNBUFFERED: "1" };
    ops.exec(spawn.command, spawn.cwd, { onData, signal: job.controller.signal, timeout: spawn.timeout, env }).then(
      ({ exitCode }) => finishJob(job, exitCode === 0 ? "done" : "failed", exitCode),
      (error) => finishJob(job, job.controller.signal.aborted ? "killed" : "failed", undefined, job.controller.signal.aborted ? undefined : error),
    ).catch(report);
    return job;
  }

  function requireJob(id) {
    const job = jobs.get(id);
    if (!job) throw new Error(`Unknown background job "${id}". Known jobs: ${[...jobs.keys()].join(", ") || "none"}.`);
    return job;
  }

  const LOOP_FIELDS = ["id", "description", "prompt", "command", "cwd", "intervalMs", "anchor", "expiresAt", "once"];

  function persistLoops() {
    const data = { loops: [...loops.values()].map((loop) => Object.fromEntries(LOOP_FIELDS.filter((field) => loop[field] !== undefined).map((field) => [field, loop[field]]))) };
    const serialized = JSON.stringify(data);
    if (serialized === lastPersisted) return;
    pi.appendEntry(LOOP_STATE, data);
    lastPersisted = serialized;
  }

  function nextFire(loop, now) {
    const elapsed = Math.max(0, now - loop.anchor);
    return loop.anchor + (Math.floor(elapsed / loop.intervalMs) + 1) * loop.intervalMs;
  }

  function sendLoop(loop) {
    loop.pending = false;
    const last = loop.finished ? " This is its last fire; the loop expires afterwards." : "";
    const header = loop.once
      ? `One-time scheduled prompt ${loop.id} "${loop.description}" (after ${formatDuration(loop.intervalMs)}) fired. It has already been removed; do not call loop_delete.`
      : `Scheduled loop ${loop.id} "${loop.description}" (every ${formatDuration(loop.intervalMs)}) fired. Results of its earlier fires may be above.${last}`;
    notify(LOOP_MESSAGE, `${header}\nTask: ${loop.prompt}`, { id: loop.id });
    if (loop.finished) removeLoop(loop.id);
  }

  // Runs the loop's command the way Pi's bash tool would (prefix, PI_* environment, spawn hook) and keeps
  // its output. At most one run per loop at a time; the run's timeout is the interval, at most 10 minutes.
  async function runCommand(loop) {
    const controller = new AbortController();
    loop.run = controller;
    const decoder = new StringDecoder("utf8");
    const startedAt = Date.now();
    let output = "";
    let exitCode;
    let error;
    const { shellPath, shellCommandPrefix } = pi.getSettings();
    const local = createLocalBashOperations({ shellPath });
    const operations = {
      exec: async (command, cwd, options) => {
        const result = await local.exec(command, cwd, {
          ...options,
          // Pi's own output accumulator is not fed: it spills long output to temp files that nothing deletes.
          onData: (data) => {
            output = (output + decoder.write(data)).slice(-MAX_RUN_OUTPUT);
          },
        });
        exitCode = result.exitCode;
        return result;
      },
    };
    // Pi's bash runs in ctx.cwd, so the session context is given the loop's saved directory.
    const runCtx = Object.create(session, { cwd: { value: loop.cwd } });
    try {
      const timeout = Math.min(loop.intervalMs, MAX_RUN_TIMEOUT) / 1000;
      await createBashToolDefinition(loop.cwd, { shellPath, commandPrefix: shellCommandPrefix, operations })
        .execute(`${loop.id}-${startedAt}`, { command: loop.command, timeout }, controller.signal, undefined, runCtx);
    } catch (caught) {
      error = caught;
    }
    if (loop.run === controller) loop.run = undefined;
    loop.lastRun = {
      startedAt,
      endedAt: Date.now(),
      exitCode,
      // Pi's timeout and abort errors embed the command output, which is kept (bounded) in output instead.
      error: error === undefined ? undefined : firstLine(error.message).slice(0, 300),
      output: lastStates(stripTerminalSequences(output + decoder.end())).trim(),
    };
    return { run: loop.lastRun, aborted: controller.signal.aborted };
  }

  function runSummary(run) {
    if (run.error) return `failed: ${run.error}`;
    return `exit ${run.exitCode}`;
  }

  function runReport(run) {
    const time = new Date(run.startedAt).toLocaleTimeString("en-GB");
    const output = run.output.length > MAX_REPORTED_OUTPUT ? `…${run.output.slice(-MAX_REPORTED_OUTPUT)}` : run.output;
    return `[${time}, ${runSummary(run)}]\n${output || "(no output)"}`;
  }

  // A command loop wakes the model only when a run prints something or does not exit 0. Reports made
  // while Pi is busy are held (the latest MAX_HELD_REPORTS) and delivered together once it settles.
  function reportRun(loop, { run, aborted }) {
    if (aborted || shuttingDown || loops.get(loop.id) !== loop) return;
    if (!run.error && run.exitCode === 0 && !run.output) return;
    loop.held.push(runReport(run));
    if (loop.held.length > MAX_HELD_REPORTS) {
      loop.held.shift();
      loop.dropped += 1;
    }
    if (session.isIdle() && !session.hasPendingMessages()) deliverHeld(loop);
  }

  function deliverHeld(loop) {
    if (!loop.held.length) return;
    const reports = loop.held.splice(0);
    const dropped = loop.dropped ? `\n(${loop.dropped} earlier report${loop.dropped === 1 ? "" : "s"} dropped while Pi was busy)` : "";
    loop.dropped = 0;
    retireIfDone(loop);
    const command = loop.command.length > 200 || loop.command.includes("\n") ? `${firstLine(loop.command).slice(0, 200)} …` : loop.command;
    notify(LOOP_MESSAGE, `Command loop ${loop.id} "${loop.description}" (every ${formatDuration(loop.intervalMs)}: ${command}) reported:${dropped}\n\n${reports.join("\n\n")}\n\nTell the user what this shows. The loop keeps running on its own; do not run the command again yourself.`, { id: loop.id });
  }

  function startRun(loop) {
    if (loop.run) throw new Error(`${loop.id} is already running.`);
    runCommand(loop).then((result) => {
      reportRun(loop, result);
      retireIfDone(loop);
    }).catch(report);
  }

  // An expired command loop stays until its last run has finished and its reports have been delivered.
  function retireIfDone(loop) {
    if (loop.finished && !loop.run && !loop.held.length && loops.get(loop.id) === loop) removeLoop(loop.id);
  }

  // A fire while Pi is busy waits for the run to settle; several missed fires collapse into one.
  // Fires due within the loop's lifetime are delivered even if Pi only settles after it expires.
  // A command loop runs on its own whether or not Pi is busy; a run still going skips the fire.
  function fireLoop(loop) {
    if (Date.now() < loop.dueAt) {
      armLoop(loop);
      return;
    }
    if (loop.command) {
      if (!loop.run) startRun(loop);
      scheduleLoop(loop, Date.now());
      return;
    }
    if (session.isIdle() && !session.hasPendingMessages()) sendLoop(loop);
    else loop.pending = true;
    if (loops.has(loop.id)) scheduleLoop(loop, Date.now());
  }

  function stopJob(job) {
    if (job.status !== "running") throw new Error(`Background job ${job.id} is not running (${job.status}).`);
    job.killedByTool = true;
    job.controller.abort();
    return `Stopped ${job.id}.`;
  }

  function armLoop(loop) {
    clearTimeout(loop.timer);
    loop.timer = setTimeout(() => {
      try {
        fireLoop(loop);
      } catch (error) {
        report(error);
      }
    }, Math.min(loop.dueAt - Date.now(), LOOP_RECHECK));
  }

  function scheduleLoop(loop, from) {
    const next = nextFire(loop, from);
    if (next > loop.expiresAt) {
      clearTimeout(loop.timer);
      if (loop.pending || loop.run || loop.held.length) loop.finished = true;
      else removeLoop(loop.id);
      return;
    }
    loop.dueAt = next;
    armLoop(loop);
  }

  function addLoop(definition) {
    const loop = { ...definition, pending: false, finished: false, timer: undefined, dueAt: definition.anchor + definition.intervalMs, run: undefined, lastRun: undefined, held: [], dropped: 0 };
    loops.set(loop.id, loop);
    // A once loop lives for a single interval, so the expiry path removes it after its fire. One still saved
    // after that time (Pi closed or reloaded before it was delivered) still owes its fire.
    if (loop.once && Date.now() >= loop.dueAt) armLoop(loop);
    else scheduleLoop(loop, Date.now());
    return loop;
  }

  function removeLoop(id) {
    const loop = loops.get(id);
    if (!loop) throw new Error(`Unknown loop "${id}". Known loops: ${[...loops.keys()].join(", ") || "none"}.`);
    clearTimeout(loop.timer);
    loop.run?.abort();
    loops.delete(id);
    persistLoops();
  }

  function loopLine(loop) {
    const now = Date.now();
    const next = loop.finished ? "last fire waiting for Pi to finish" : `next in ${formatDuration(loop.dueAt - now)}`;
    const task = loop.command ? `$ ${loop.command}` : loop.prompt;
    if (loop.once) return `${loop.id} · ${loop.description} · once · ${loop.finished ? next : `fires in ${formatDuration(loop.dueAt - now)}`} · ${task}`;
    const last = loop.command && loop.lastRun ? ` · last run ${runSummary(loop.lastRun)}` : "";
    return `${loop.id} · ${loop.description} · every ${formatDuration(loop.intervalMs)} · ${next}${last} · expires in ${formatDuration(loop.expiresAt - now)} · ${task}`;
  }

  function validateLoop(definition, entryId, seen) {
    const bad = (field) => new Error(`Session entry ${entryId} (${LOOP_STATE}) has an invalid ${field}: ${JSON.stringify(definition)}`);
    if (typeof definition?.id !== "string" || !/^loop\d+$/.test(definition.id) || seen.has(definition.id)) throw bad("id");
    if (typeof definition.description !== "string" || !definition.description.trim() || definition.description.length > MAX_DESCRIPTION) throw bad(`description (1 to ${MAX_DESCRIPTION} characters)`);
    if ((definition.prompt === undefined) === (definition.command === undefined)) throw bad("task (exactly one of prompt and command)");
    if (definition.prompt !== undefined && (typeof definition.prompt !== "string" || !definition.prompt.trim() || definition.prompt.length > MAX_LOOP_PROMPT)) throw bad(`prompt (1 to ${MAX_LOOP_PROMPT} characters)`);
    if (definition.command !== undefined) {
      if (typeof definition.command !== "string" || !definition.command.trim() || definition.command.length > MAX_LOOP_PROMPT) throw bad(`command (1 to ${MAX_LOOP_PROMPT} characters)`);
      if (typeof definition.cwd !== "string" || !definition.cwd.startsWith("/")) throw bad("cwd");
      if (definition.once !== undefined) throw bad("once (command loops repeat)");
    } else if (definition.cwd !== undefined) throw bad("cwd (only command loops have one)");
    if (!Number.isInteger(definition.intervalMs) || definition.intervalMs < MIN_INTERVAL || definition.intervalMs > MAX_INTERVAL) throw bad("intervalMs");
    if (!Number.isFinite(definition.anchor)) throw bad("anchor");
    if (!Number.isFinite(definition.expiresAt) || definition.expiresAt < definition.anchor) throw bad("expiresAt");
    if (definition.once !== undefined && (definition.once !== true || definition.expiresAt !== definition.anchor + definition.intervalMs)) throw bad("once");
    seen.add(definition.id);
  }

  function stopAll() {
    for (const job of jobs.values()) if (job.status === "running") job.controller.abort();
    for (const loop of loops.values()) {
      clearTimeout(loop.timer);
      loop.run?.abort();
    }
    for (const batch of batches.values()) clearTimeout(batch.timer);
  }

  // Ids continue after the highest one already in this session, so a /reload never reuses an id
  // that earlier messages still mention.
  function restoreJobSeq(ctx) {
    for (const entry of ctx.sessionManager.getBranch()) {
      const message = entry.type === "message" ? entry.message : undefined;
      if (message?.role !== "toolResult" || message.toolName !== "bash") continue;
      const id = message.details?.background_job;
      if (typeof id !== "string") continue;
      const number = Number(id.slice(2));
      if (!/^bg\d+$/.test(id) || !Number.isSafeInteger(number)) throw new Error(`Session entry ${entry.id} has an invalid background_job id: ${JSON.stringify(id)}`);
      jobSeq = Math.max(jobSeq, number);
    }
  }

  // Loops follow the active branch, so they are rebuilt on session start and on /tree navigation.
  function restoreLoops(ctx) {
    session = ctx;
    for (const loop of loops.values()) {
      clearTimeout(loop.timer);
      loop.run?.abort();
    }
    loops.clear();
    restoreJobSeq(ctx);
    const saved = ctx.sessionManager.getBranch().filter((entry) => entry.type === "custom" && entry.customType === LOOP_STATE).at(-1);
    lastPersisted = saved ? JSON.stringify(saved.data) : undefined;
    if (saved) {
      if (!Array.isArray(saved.data?.loops)) throw new Error(`Session entry ${saved.id} (${LOOP_STATE}) has no loops array: ${JSON.stringify(saved.data)}`);
      const seen = new Set();
      for (const definition of saved.data.loops) validateLoop(definition, saved.id, seen);
      const now = Date.now();
      for (const definition of saved.data.loops) {
        loopSeq = Math.max(loopSeq, Number(definition.id.slice(4)));
        if (definition.once || definition.expiresAt > now) addLoop(definition);
      }
    }
  }

  pi.on("session_start", (_event, ctx) => {
    shuttingDown = false;
    restoreLoops(ctx);
  });

  pi.on("session_tree", (_event, ctx) => restoreLoops(ctx));

  pi.on("agent_start", () => {
    runSeq += 1;
  });

  pi.on("agent_settled", () => {
    for (const [run, batch] of batches) {
      if (batch.closed) continue;
      batch.closed = true;
      settleBatch(run);
    }
    for (const loop of [...loops.values()]) {
      if (loop.pending) sendLoop(loop);
      deliverHeld(loop);
    }
  });

  pi.on("session_shutdown", () => {
    shuttingDown = true;
    stopAll();
  });

  // Background runs extend Pi's own bash tool instead of adding a separate one, so permission guards
  // that analyse "bash" commands (pi-automode's parser and deterministic denials) cover them too.
  const builtinBash = createBashToolDefinition(process.cwd());
  pi.registerTool({
    ...builtinBash,
    description: `${builtinBash.description} With background: true the command starts in the background and the call returns a job id immediately; you are notified when it exits, and when an output line first matches notify_on. With every, the command runs now (its result is returned) and then again at that interval on its own, without you; you are notified only when a run prints something or does not exit 0.`,
    promptGuidelines: [
      ...(builtinBash.promptGuidelines ?? []),
      "Use bash with background: true for commands that may take more than a minute or never exit, such as dev servers, watchers, builds, long test suites and downloads. Do not poll background jobs with sleep; their completion arrives as a message. Check them with bg_status and stop them with bg_kill.",
      "With bash background: true, do not add nohup, a trailing &, or a redirect of the output to a file: the job already runs detached from the turn, and its output must reach the log that bg_status and notify_on read.",
      "Use bash notify_on (with background: true) and a regular expression to be told when a long-running command prints a specific line, such as a server's ready message.",
      "For a repeated check (every few minutes, report new errors, tell me when X changes), prefer bash with every and a command that prints only what is new and prints nothing when there is nothing to report. If the check needs state between runs, such as a log offset, first write a script file that keeps it, then loop that script. Use loop_create only when each run needs your judgement.",
      "Whenever you use bash background or every, give description: a short label of 2 to 6 words, such as 'Steam log errors'. It names the job or loop for the user.",
    ],
    parameters: Type.Object({
      ...builtinBash.parameters.properties,
      background: Type.Optional(Type.Boolean({ description: "Run in the background and return a job id immediately" })),
      notify_on: Type.Optional(Type.String({ description: "With background: true, a JavaScript regular expression; notify once when an output line first matches it" })),
      every: Type.Optional(Type.String({ description: "Run the command now and then repeatedly at this interval (whole number followed by s, m, h or d, between 30s and 7d) until the loop is deleted; each run's timeout is the interval, at most 10m" })),
      description: Type.Optional(Type.String({ description: `Short label of 2 to 6 words naming it for the user; required with background or every (max ${MAX_DESCRIPTION} characters)` })),
    }),
    outputSchema: Type.Union([
      builtinBash.outputSchema,
      Type.Object({ background_job: Type.String(), log: Type.String() }),
    ]),
    async execute(toolCallId, params, signal, onUpdate, ctx) {
      const { background, notify_on, every, description, ...bashParams } = params;
      if (notify_on !== undefined && !background) throw new Error("bash notify_on requires background: true.");
      if (every !== undefined && background) throw new Error("bash every and background cannot be combined: a loop already runs on its own.");
      const { shellPath, shellCommandPrefix } = pi.getSettings();
      if (every !== undefined) return createCommandLoop(params, signal, ctx);
      if (!background) {
        return createBashToolDefinition(ctx.cwd, { shellPath, commandPrefix: shellCommandPrefix }).execute(toolCallId, bashParams, signal, onUpdate, ctx);
      }
      const jobDescription = requireDescription(description, "bash background");
      // Pi's own bash prepares the command prefix, PI_* environment and spawn hook; its process
      // launch is redirected into a background job that outlives this call.
      let job;
      const launch = {
        exec: async (command, cwd, { env, timeout }) => {
          job = startJob(params.command, jobDescription, { command, cwd, env, timeout }, notify_on);
          return { exitCode: 0 };
        },
      };
      await createBashToolDefinition(ctx.cwd, { shellPath, commandPrefix: shellCommandPrefix, operations: launch }).execute(toolCallId, bashParams, undefined, undefined, ctx);
      return {
        content: [{ type: "text", text: `Started background job ${job.id}: ${job.command}\nLog: ${job.logPath}` }],
        details: { background_job: job.id },
        structuredContent: { background_job: job.id, log: job.logPath },
      };
    },
  });

  async function createCommandLoop(params, signal, ctx) {
    if (params.timeout !== undefined) throw new Error("bash every does not take timeout: each run's timeout is the interval, at most 10m.");
    if (loops.size >= MAX_LOOPS) throw new Error(`Loop limit reached (${MAX_LOOPS}); delete one with loop_delete first.`);
    const description = requireDescription(params.description, "bash every");
    const intervalMs = parseInterval(params.every);
    const now = Date.now();
    const definition = { id: `loop${loopSeq + 1}`, description, command: params.command, cwd: ctx.cwd, intervalMs, anchor: now, expiresAt: now + LOOP_TTL };
    validateLoop(definition, "(new loop)", new Set(loops.keys()));
    loopSeq += 1;
    const loop = addLoop(definition);
    persistLoops();
    const stop = () => loop.run?.abort();
    signal?.addEventListener("abort", stop);
    let result;
    try {
      result = await runCommand(loop);
    } finally {
      signal?.removeEventListener("abort", stop);
    }
    const created = `Created command loop ${loop.id} "${description}": runs every ${formatDuration(intervalMs)} on its own (next in ${formatDuration(loop.dueAt - Date.now())}). You will be notified only when a run prints something or does not exit 0; delete it with loop_delete.`;
    return text(`${created}\nFirst run ${runReport(result.run)}`);
  }

  pi.registerTool({
    name: "bg_status",
    label: "Background status",
    description: "List background jobs, or show one job's state and recent output.",
    promptSnippet: "Show background job state and recent output",
    parameters: Type.Object({
      id: Type.Optional(Type.String({ description: "Job id such as bg1; omit to list all jobs" })),
      lines: Type.Optional(Type.Integer({ minimum: 1, maximum: TAIL_LINES, description: `Output lines to show for one job (max ${TAIL_LINES})` })),
    }),
    async execute(_id, params) {
      if (params.id === undefined) return text([...jobs.values()].map(jobLine).join("\n") || "No background jobs.");
      const job = requireJob(params.id);
      return text(`${jobLine(job)}\nLog: ${job.logPath}\n${jobTail(job, params.lines ?? 20)}`);
    },
  });

  pi.registerTool({
    name: "bg_kill",
    label: "Background kill",
    description: "Stop a running background job and its child processes.",
    promptSnippet: "Stop a background job",
    parameters: Type.Object({ id: Type.String({ description: "Job id such as bg1" }) }),
    async execute(_id, params) {
      return text(stopJob(requireJob(params.id)));
    },
  });

  pi.registerTool({
    name: "loop_create",
    label: "Loop create",
    description: `Repeat a prompt in this session at a fixed interval (30s to 7d), or run it once after that delay with once: true. Every fire costs a model turn; for checks a command can do, use bash with every instead. Each fire arrives as a message that starts a turn once Pi is idle; fires missed while busy collapse into one. Loops expire after 7 days and survive /reload and resuming the session. At most ${MAX_LOOPS} loops.`,
    promptSnippet: "Repeat a prompt in this session at a fixed interval",
    promptGuidelines: [
      "Use loop_create when the user asks for something repeated that needs your judgement on each run, such as reviewing new PR comments every 30 minutes. For checks a command or script can do, use bash with every instead.",
      "For something to do a single time after a delay (in 10 minutes, check X), use loop_create with once: true; do not make a repeating loop that deletes itself.",
      "Write a loop_create prompt as a standing order that still makes sense when it fires hours later, after earlier context may have been compacted: name exactly what to check and where, what earlier state to compare against, and what to report.",
      "Give a loop_create prompt a stop condition when the task has one (for example: once the deploy succeeds, report it and delete this loop with loop_delete). Within one fire, do the check once; do not wait or poll for the next interval.",
    ],
    parameters: Type.Object({
      interval: Type.String({ description: "Whole number followed by s, m, h or d, such as 30m; between 30s and 7d" }),
      description: Type.String({ description: `Short label of 2 to 6 words naming it for the user (max ${MAX_DESCRIPTION} characters)` }),
      prompt: Type.String({ description: "What to do on each fire" }),
      fire_now: Type.Optional(Type.Boolean({ description: "Also fire once as soon as the current turn finishes" })),
      once: Type.Optional(Type.Boolean({ description: "Fire a single time, interval from now, then remove the loop" })),
    }),
    async execute(_id, params) {
      if (loops.size >= MAX_LOOPS) throw new Error(`Loop limit reached (${MAX_LOOPS}); delete one with loop_delete first.`);
      if (params.once && params.fire_now) throw new Error("once and fire_now cannot be combined; for a task to do right now, just do it.");
      const intervalMs = parseInterval(params.interval);
      const now = Date.now();
      const definition = { id: `loop${loopSeq + 1}`, description: requireDescription(params.description, "loop_create"), prompt: params.prompt, intervalMs, anchor: now, expiresAt: now + (params.once ? intervalMs : LOOP_TTL), ...(params.once ? { once: true } : {}) };
      validateLoop(definition, "(new loop)", new Set(loops.keys()));
      loopSeq += 1;
      const loop = addLoop(definition);
      if (params.fire_now) loop.pending = true;
      persistLoops();
      return text(`Created ${loopLine(loop)}`);
    },
  });

  pi.registerTool({
    name: "loop_list",
    label: "Loop list",
    description: "List the loops scheduled in this session.",
    promptSnippet: "List scheduled loops",
    parameters: Type.Object({}),
    async execute() {
      return text([...loops.values()].map(loopLine).join("\n") || "No loops.");
    },
  });

  pi.registerTool({
    name: "loop_delete",
    label: "Loop delete",
    description: "Delete a scheduled loop (prompt or command loop).",
    promptSnippet: "Delete a scheduled loop",
    parameters: Type.Object({ id: Type.String({ description: "Loop id such as loop1" }) }),
    async execute(_id, params) {
      removeLoop(params.id);
      return text(`Deleted ${params.id}.`);
    },
  });
}
