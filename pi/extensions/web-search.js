// Gives the model the provider's server-side web search, as Codex does. The
// search runs inside the same model response, so a query costs no extra
// tool round trip through Pi.

import { Box, Text } from "@earendil-works/pi-tui";

const OPENAI_WEB_SEARCH = { type: "web_search" };
const SOURCES_ENTRY = "web-search-sources";

function hostname(url) {
  return new URL(url).hostname.replace(/^www\./, "");
}

export default function (pi) {
  let consulted = new Set();

  pi.registerEntryRenderer(SOURCES_ENTRY, (entry, { expanded }, theme) => {
    const urls = entry.data.urls;
    const box = new Box(1, 0, (text) => theme.bg("customMessageBg", text));
    const domains = [...new Set(urls.map(hostname))].join(", ");
    box.addChild(new Text(`${theme.fg("accent", `Web sources (${urls.length})`)} ${theme.fg("dim", domains)}`, 0, 0));
    if (expanded) {
      for (const url of urls) box.addChild(new Text(theme.fg("muted", url), 0, 0));
    }
    return box;
  });

  // Pi's default system prompt has no current date; without it the model
  // anchors searches to its training cutoff. Date only: a timestamp would
  // change the system prompt on every request and defeat the prompt cache.
  pi.on("before_agent_start", (event) => {
    const now = new Date();
    const date = now.toLocaleDateString("en-CA");
    const weekday = now.toLocaleDateString("en-US", { weekday: "long" });
    return { systemPrompt: `${event.systemPrompt}\n\nCurrent date: ${date} (${weekday})` };
  });

  pi.on("before_provider_request", (event, ctx) => {
    if (ctx.model?.provider !== "openai") return undefined;
    const payload = event.payload;
    return {
      ...payload,
      tools: [...(payload.tools ?? []), OPENAI_WEB_SEARCH],
      include: [...(payload.include ?? []), "web_search_call.action.sources"],
    };
  });

  // The answer text cites only some pages; this records every page the
  // server-side search returned or opened, for the user only.
  pi.on("turn_start", () => {
    consulted = new Set();
  });

  pi.on("provider_stream_event", (event) => {
    const data = event.data;
    if (data?.type !== "response.output_item.done" || data.item?.type !== "web_search_call") return;
    const action = data.item.action;
    for (const source of action.sources ?? []) consulted.add(source.url);
    if (action.url) consulted.add(action.url);
  });

  pi.on("turn_end", () => {
    if (consulted.size === 0) return;
    pi.appendEntry(SOURCES_ENTRY, { urls: [...consulted] });
    consulted = new Set();
  });
}
