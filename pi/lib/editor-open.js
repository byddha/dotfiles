import { homedir } from "node:os";
import { isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export function resolveEditTarget(path, cwd, line) {
  if (typeof path !== "string" || !path || path.includes("\0")) throw new TypeError(`editor-open: invalid path ${JSON.stringify(path)}`);
  if (typeof cwd !== "string" || !isAbsolute(cwd)) throw new TypeError(`editor-open: invalid cwd ${JSON.stringify(cwd)}`);
  if (!Number.isSafeInteger(line) || line < 1) throw new TypeError(`editor-open: invalid line ${JSON.stringify(line)}`);
  let expanded = path.replace(/[\u00A0\u2000-\u200A\u202F\u205F\u3000]/g, " ").replace(/^@/, "");
  if (expanded === "~") expanded = homedir();
  else if (expanded.startsWith("~/")) expanded = join(homedir(), expanded.slice(2));
  else if (expanded.startsWith("file://")) expanded = fileURLToPath(expanded);
  return { path: resolve(cwd, expanded), cwd: resolve(cwd), line };
}

export function createNvimOpener({ stat, spawn, feedback }) {
  const pending = new Set();
  let disposed = false;
  const report = (message, tone, point) => {
    if (!disposed) feedback(message, tone, point);
  };

  function launch(target, point) {
    return new Promise((resolveLaunch, rejectLaunch) => {
      // Ghostty consumes +cmd arguments before spawning Neovim.
      const child = spawn("/usr/bin/ghostty", [
        `--working-directory=${target.cwd}`, "-e", "/usr/bin/nvim", "-c", String(target.line), "--", target.path,
      ], { cwd: target.cwd, detached: true, stdio: "ignore", shell: false });
      let started = false;
      let failed = false;
      const fail = (error) => {
        if (failed) return;
        failed = true;
        if (started) report(`✕ Nvim: ${error.message}`, "error", point);
        else rejectLaunch(error);
      };
      child.once("error", fail);
      child.once("close", (code, signal) => {
        if (code !== 0) fail(new Error(`Ghostty ${signal ? `terminated by ${signal}` : `exited with code ${code}`} (${target.path})`));
      });
      child.once("spawn", () => {
        started = true;
        child.unref();
        resolveLaunch();
      });
    });
  }

  return {
    async open(target, point) {
      const path = target?.path;
      if (disposed || pending.has(path)) return false;
      pending.add(path);
      try {
        if (typeof path !== "string" || !isAbsolute(path) || typeof target.cwd !== "string" || !isAbsolute(target.cwd)
          || !Number.isSafeInteger(target.line) || target.line < 1) {
          throw new TypeError(`invalid editor target ${JSON.stringify(target)}`);
        }
        const info = await stat(target.path);
        if (!info.isFile()) throw new Error(`Not a regular file: ${target.path}`);
        if (disposed) return false;
        await launch(target, point);
        report("↗ Opening in Nvim", "success", point);
        return true;
      } catch (error) {
        const message = error.code === "ENOENT" && error.path === path
          ? `File no longer exists: ${path}` : error.message;
        report(`✕ ${message}`, "error", point);
        return false;
      } finally {
        pending.delete(path);
      }
    },
    dispose() { disposed = true; },
  };
}
