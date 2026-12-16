import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, truncateSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { setImmediate } from "node:timers/promises";

test("favicon cache shares requests, limits downloads, and pauses on throttling", async t => {
  const home = mkdtempSync(join(tmpdir(), "pi-icons-"));
  const previous = process.env.HOME;
  process.env.HOME = home;
  t.after(() => {
    process.env.HOME = previous;
    rmSync(home, { recursive: true });
  });
  const { cacheIcon, iconPath, pendingIcon } = await import("../lib/favicon-cache.js");
  const { cachedIcons } = await import("../lib/favicons.js");
  assert.equal(iconPath("../escape.com"), undefined);
  assert.equal(iconPath("localhost"), undefined);
  const png = execFileSync("magick", ["-size", "16x16", "xc:red", "png:-"]);
  let requests = 0;
  const gate = Promise.withResolvers();
  t.mock.method(globalThis, "fetch", async url => {
    if (url.startsWith("https://www.google.com/")) {
      requests++;
      if (url.includes("limited.test")) return new Response(null, { status: 429 });
      await gate.promise;
      return Response.redirect("https://t1.gstatic.com/faviconV2?size=32", 301);
    }
    return new Response(png, { headers: { "content-type": "image/png" } });
  });
  const first = cacheIcon("one.test");
  assert.equal(cacheIcon("one.test"), first);
  const jobs = [first, cacheIcon("two.test"), cacheIcon("three.test")];
  await setImmediate();
  assert.equal(requests, 2);
  gate.resolve();
  assert.deepEqual(await Promise.all(jobs), [true, true, true]);
  assert.equal(await cacheIcon("one.test"), false);
  assert.equal(requests, 3);
  const icon = cachedIcons({ write() {} });
  assert.equal(icon("missing.test"), "");
  truncateSync(iconPath("one.test"), 0);
  assert.equal(icon("one.test"), "");
  assert.equal(await cacheIcon("one.test"), true);
  assert.equal(pendingIcon("one.test"), undefined);
  assert.ok(icon("one.test"));
  await assert.rejects(cacheIcon("limited.test"), /429/);
  assert.equal(await cacheIcon("paused.test"), false);
  assert.equal(requests, 5);
});
