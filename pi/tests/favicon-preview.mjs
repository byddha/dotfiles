import { cacheIcon, iconPath } from "../lib/favicon-cache.js";
import { alias, importPkg } from "./pi-runtime.mjs";

const { getCapabilities } = await import(alias["@earendil-works/pi-tui"]);
if (!process.stdout.isTTY || getCapabilities().images !== "kitty") throw new Error("This preview requires a terminal with Kitty graphics enabled");
const domains = process.argv.length > 2 ? process.argv.slice(2) : ["github.com", "wikipedia.org", "reddit.com", "stackoverflow.com"];
for (const domain of domains) {
  if (!iconPath(domain)) throw new Error(`Expected a bare domain: ${domain}`);
}
await Promise.all(domains.map(cacheIcon));

const host = await import(alias["@earendil-works/pi-coding-agent"]);
const themes = await import(new URL("./modes/interactive/theme/theme.js", `file://${alias["@earendil-works/pi-coding-agent"]}`));
host.initTheme("dark", false);
const web = await importPkg("extensions/web-search.js");
let render;
web.default({ on() {}, registerEntryRenderer(_, renderer) { render = renderer; } });
const urls = domains.map(domain => `https://${domain}/`);
const box = render({ data: { urls } }, { expanded: false }, themes.theme);
console.log(box.render(process.stdout.columns).join("\n"));
