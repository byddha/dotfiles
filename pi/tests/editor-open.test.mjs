import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { spawnSync } from "node:child_process";
import { mkdtemp, mkdir, rm, stat, symlink, unlink, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { createNvimOpener, resolveEditTarget } from "../lib/editor-open.js";

const target = { path: "/project/src/file.ts", cwd: "/project", line: 42 };
const point = { x: 90, y: 12 };
const start = (child) => child.emit("spawn");

function fixture(t, inspect, onSpawn) {
  const inspected = [];
  const launched = [];
  const messages = [];
  const opener = createNvimOpener({
    stat: (path) => { inspected.push(path); return inspect(path); },
    spawn(command, args, options) {
      const child = new EventEmitter();
      child.unrefs = 0;
      child.unref = () => { child.unrefs++; };
      launched.push({ command, args, options, child });
      queueMicrotask(() => onSpawn(child));
      return child;
    },
    feedback: (text, tone, position) => messages.push({ text, tone, point: position }),
  });
  t.after(() => opener.dispose());
  return { opener, inspected, launched, messages };
}

async function directory(t) {
  const path = await mkdtemp(join(tmpdir(), "pi-editor-open-"));
  t.after(() => rm(path, { recursive: true, force: true }));
  return path;
}

test("targets capture the tool cwd and normalize paths like the native edit tool without filesystem access", () => {
  for (const [path, expected] of [
    ["src/file.ts", "/project/src/file.ts"], ["../other.js", "/other.js"],
    ["@src/file.ts", "/project/src/file.ts"], ["file\u00a0name.js", "/project/file name.js"],
    ["~/a b.py", join(homedir(), "a b.py")], ["~//a b.py", join(homedir(), "a b.py")], ["~", homedir()],
    ["file:///tmp/a%20b.ts", "/tmp/a b.ts"], ["/absolute/file.ts", "/absolute/file.ts"],
  ]) assert.deepEqual(resolveEditTarget(path, "/project", 42), { path: expected, cwd: "/project", line: 42 });
  for (const line of [0, -1, 1.5, NaN, "42", undefined]) assert.throws(() => resolveEditTarget("a", "/project", line), /invalid line/);
  for (const cwd of ["relative", "", undefined]) assert.throws(() => resolveEditTarget("a", cwd, 1), /invalid cwd/);
  for (const path of ["", "a\0b", undefined]) assert.throws(() => resolveEditTarget(path, "/project", 1), /invalid path/);
});

test("opening checks the file only on demand and passes literal argv to an independent Ghostty/Nvim process", async (t) => {
  const cwd = await directory(t);
  const path = join(cwd, "file ; $(no-shell) ' quote.ts");
  await writeFile(path, "one\ntwo\nthree\n");
  const f = fixture(t, stat, start);
  const current = resolveEditTarget(path, cwd, 3);
  assert.deepEqual(f.inspected, []);
  assert.deepEqual(f.launched, []);
  assert.equal(await f.opener.open(current, point), true);
  assert.deepEqual(f.inspected, [path]);
  assert.equal(f.launched[0].command, "/usr/bin/ghostty");
  assert.deepEqual(f.launched[0].args, [`--working-directory=${cwd}`, "-e", "/usr/bin/nvim", "-c", "3", "--", path]);
  assert.ok(f.launched[0].args.every((arg) => !arg.startsWith("+")), "Ghostty consumes +cmd arguments");
  assert.deepEqual(f.launched[0].options, { cwd, detached: true, stdio: "ignore", shell: false });
  assert.equal(f.launched[0].child.unrefs, 1);
  assert.deepEqual(f.messages, [{ text: "↗ Opening in Nvim", tone: "success", point }]);
});

test("installed Nvim accepts the exact line/file argv and clamps deleted EOF positions without a GUI", async (t) => {
  const cwd = await directory(t);
  const path = join(cwd, "a file ' quoted.ts");
  await writeFile(path, "one\ntwo\nthree\n");
  for (const line of [3, 999]) {
    const process = spawnSync("/usr/bin/nvim", [
      "--headless", "-u", "NONE", "-i", "NONE", "-c", String(line),
      "-c", 'lua print("NVIM_LINE=" .. vim.fn.line(".") .. " PATH=" .. vim.fn.expand("%:p"))', "-c", "qa!", "--", path,
    ], { cwd, encoding: "utf8", timeout: 5000 });
    assert.equal(process.error, undefined);
    assert.equal(process.status, 0, process.stderr);
    assert.ok((process.stdout + process.stderr).includes(`NVIM_LINE=3 PATH=${path}`));
  }
});

test("a file removed after rendering is not launched, and a later click checks it again", async (t) => {
  const cwd = await directory(t);
  const path = join(cwd, "file.ts");
  await writeFile(path, "source");
  const current = resolveEditTarget(path, cwd, 1);
  const f = fixture(t, stat, start);
  await unlink(path);
  assert.equal(await f.opener.open(current, point), false);
  assert.equal(f.launched.length, 0);
  assert.match(f.messages[0].text, /File no longer exists/);
  assert.equal(f.messages[0].tone, "error");
  await writeFile(path, "restored");
  assert.equal(await f.opener.open(current, point), true);
  assert.deepEqual(f.inspected, [path, path]);
  assert.equal(f.launched.length, 1);
});

test("directories and broken symlinks are rejected; valid symlinks open without rereading the file", async (t) => {
  const cwd = await directory(t);
  const folder = join(cwd, "folder");
  const path = join(cwd, "file.ts");
  const link = join(cwd, "link.ts");
  await mkdir(folder);
  await writeFile(path, "source");
  await symlink(path, link);
  const f = fixture(t, stat, start);
  assert.equal(await f.opener.open(resolveEditTarget(folder, cwd, 1), point), false);
  assert.match(f.messages.at(-1).text, /Not a regular file/);
  assert.equal(await f.opener.open(resolveEditTarget(link, cwd, 1), point), true);
  assert.equal(f.launched[0].args.at(-1), link);
  await unlink(path);
  assert.equal(await f.opener.open(resolveEditTarget(link, cwd, 1), point), false);
  assert.equal(f.launched.length, 1);
});

test("stat permission failures remain distinct from missing files", async (t) => {
  const f = fixture(t, async () => { throw Object.assign(new Error("EACCES: permission denied /project/src/file.ts"), { code: "EACCES", path: target.path }); }, start);
  assert.equal(await f.opener.open(target, point), false);
  assert.match(f.messages[0].text, /EACCES/);
  assert.ok(!f.messages[0].text.includes("no longer exists"));
  assert.equal(f.launched.length, 0);
});

test("spawn failures identify the terminal executable and are not reported twice", async (t) => {
  const f = fixture(t, async () => ({ isFile: () => true }), (child) => {
    child.emit("error", Object.assign(new Error("spawn /usr/bin/ghostty ENOENT"), { code: "ENOENT", path: "/usr/bin/ghostty" }));
    child.emit("close", -2, null);
  });
  assert.equal(await f.opener.open(target, point), false);
  assert.equal(f.messages.length, 1);
  assert.match(f.messages[0].text, /ghostty ENOENT/);
  assert.ok(!f.messages[0].text.includes("File no longer exists"));
});

test("nonzero terminal exits after spawn are reported rather than claiming the editor opened", async (t) => {
  const f = fixture(t, async () => ({ isFile: () => true }), start);
  assert.equal(await f.opener.open(target, point), true);
  assert.match(f.messages[0].text, /Opening/);
  f.launched[0].child.emit("close", 1, null);
  f.launched[0].child.emit("error", new Error("duplicate failure"));
  assert.equal(f.messages.length, 2);
  assert.match(f.messages[1].text, /Ghostty exited with code 1.*file.ts/);
  assert.equal(f.messages[1].tone, "error");
});

test("repeated clicks on a pending file do not repeat stat or spawn", async (t) => {
  let checked;
  const waiting = new Promise((resolve) => { checked = resolve; });
  const f = fixture(t, () => waiting, start);
  const first = f.opener.open(target, point);
  assert.equal(await f.opener.open({ ...target, line: 12 }, point), false);
  assert.equal(f.inspected.length, 1);
  checked({ isFile: () => true });
  assert.equal(await first, true);
  assert.equal(f.launched.length, 1);
  assert.equal(await f.opener.open(target, point), true);
  assert.equal(f.launched.length, 2);
});

test("teardown cancels a pending check, ignores new clicks and suppresses stale UI feedback", async (t) => {
  let checked;
  const waiting = new Promise((resolve) => { checked = resolve; });
  const f = fixture(t, () => waiting, start);
  const opening = f.opener.open(target, point);
  f.opener.dispose();
  checked({ isFile: () => true });
  assert.equal(await opening, false);
  assert.equal(await f.opener.open(target, point), false);
  assert.equal(f.launched.length, 0);
  assert.equal(f.messages.length, 0);
  const running = fixture(t, async () => ({ isFile: () => true }), start);
  await running.opener.open(target, point);
  running.opener.dispose();
  running.launched[0].child.emit("close", 1, null);
  assert.equal(running.messages.length, 1);
});

test("invalid targets fail explicitly before filesystem or process access", async (t) => {
  const f = fixture(t, async () => assert.fail("stat should not run"), start);
  for (const value of [null, {}, { ...target, path: "relative" }, { ...target, line: 0 }, { ...target, cwd: undefined }]) {
    assert.equal(await f.opener.open(value, point), false);
    assert.match(f.messages.at(-1).text, /invalid editor target/);
  }
  assert.equal(f.inspected.length, 0);
  assert.equal(f.launched.length, 0);
});
