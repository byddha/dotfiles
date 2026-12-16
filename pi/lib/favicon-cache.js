import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { statSync } from "node:fs";
import { mkdir, rename, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

export const iconBytes = 32 * 32 * 4;
const dir = join(homedir(), ".cache/pi/favicons");
const pending = new Map();
const queue = [];
let active = 0;
let pausedUntil = 0;

export function iconPath(domain) {
  if (domain.length > 210 || !/^(?:[a-z0-9-]{1,63}\.)+[a-z]{2,63}$/.test(domain)) return;
  return join(dir, `${domain}.rgba`);
}

function isCached(path) {
  return statSync(path, { throwIfNoEntry: false })?.size === iconBytes;
}

async function request(url, signal) {
  const res = await fetch(url, { redirect: "manual", signal });
  if (res.status === 429) pausedUntil = Date.now() + 300_000;
  return res;
}

async function download(domain, path) {
  if (isCached(path)) return false;
  const signal = AbortSignal.timeout(5000);
  const redirect = await request(`https://www.google.com/s2/favicons?domain=${domain}&sz=32`, signal);
  await redirect.body?.cancel();
  if (redirect.status !== 301 && redirect.status !== 302) throw new Error(`Google S2: HTTP ${redirect.status}`);
  const location = redirect.headers.get("location");
  if (!/^https:\/\/t\d+\.gstatic\.com\/faviconV2\?/.test(location)) throw new Error(`Unexpected favicon redirect: ${location}`);
  const image = await request(location, signal);
  if (image.status === 404) {
    await image.body?.cancel();
    return false;
  }
  const type = image.headers.get("content-type");
  if (!image.ok || (type !== "image/png" && type !== "image/jpeg")) {
    await image.body?.cancel();
    throw new Error(`Expected PNG or JPEG, got HTTP ${image.status} ${type}`);
  }
  const chunks = [];
  let size = 0;
  for await (const chunk of image.body) {
    size += chunk.length;
    if (size > 65536) throw new Error("Oversized favicon");
    chunks.push(chunk);
  }
  const input = Buffer.concat(chunks);
  const format = type === "image/png" ? "png" : "jpeg";
  const pixels = await new Promise((resolve, reject) => {
    const child = execFile("magick", ["-limit", "width", "256", "-limit", "height", "256", `${format}:-`,
      "-resize", "32x32", "-background", "none", "-gravity", "center", "-extent", "32x32", "-depth", "8", "rgba:-"],
      { encoding: "buffer", timeout: 3000, maxBuffer: iconBytes },
      (error, stdout) => error ? reject(error) : resolve(stdout));
    child.stdin.on("error", reject);
    child.stdin.end(input);
  });
  if (pixels.length !== iconBytes) throw new Error("Expected 32x32 RGBA pixels");
  await mkdir(dir, { recursive: true });
  const temp = join(dir, randomUUID());
  await writeFile(temp, pixels);
  await rename(temp, path);
  return true;
}

function run() {
  while (active < 2 && queue.length) {
    const { domain, path, resolve, reject } = queue.shift();
    if (Date.now() < pausedUntil) {
      pending.delete(domain);
      resolve(false);
      continue;
    }
    active++;
    download(domain, path).finally(() => {
      pending.delete(domain);
      active--;
      run();
    }).then(resolve, reject);
  }
}

export function pendingIcon(domain) {
  return pending.get(domain);
}

export function cacheIcon(domain) {
  const path = iconPath(domain);
  if (!path || isCached(path)) return Promise.resolve(false);
  if (pending.has(domain)) return pending.get(domain);
  const job = Promise.withResolvers();
  pending.set(domain, job.promise);
  queue.push({ domain, path, ...job });
  run();
  return job.promise;
}
