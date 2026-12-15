import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const pkgRoot = new URL("../", import.meta.url);
export const agentRoot = pathToFileURL(`${join(homedir(), ".pi/agent")}/`);

const version = readFileSync(new URL("install/current-version", agentRoot), "utf8").trim();
const require = createRequire(new URL(`install/releases/${version}/package.json`, agentRoot));
const { createJiti } = await import(pathToFileURL(require.resolve("jiti")));

export const alias = Object.fromEntries(
  ["@earendil-works/pi-coding-agent", "@earendil-works/pi-tui"].map((name) => [
    name,
    fileURLToPath(new URL(`install/releases/${version}/node_modules/${name}/dist/index.js`, agentRoot)),
  ]),
);

export const jiti = createJiti(import.meta.url, { alias, moduleCache: false });
export const importPkg = (path) => jiti.import(fileURLToPath(new URL(path, pkgRoot)));
