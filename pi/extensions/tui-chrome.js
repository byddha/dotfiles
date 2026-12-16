import { spawn } from "node:child_process";
import { stat } from "node:fs/promises";
import { copyToClipboard, CustomEditor } from "@earendil-works/pi-coding-agent";
import { replaceControlCharacters } from "@earendil-works/pi-tui";
import { compactEditorDock, floatAutocompleteAbove } from "../lib/autocomplete-above.js";
import { codeBlocks, installCodePanels } from "../lib/code-panels.js";
import { createActionToast } from "../lib/action-toast.js";
import { createNvimOpener } from "../lib/editor-open.js";
import { installLinkHover } from "../lib/link-hover.js";
import { disposeAll } from "../lib/prototype-patch.js";
import { bindInteractiveLayout, installTranscript } from "../lib/transcript.js";

// The only owner of the editor slot. Pi builds a new editor on every
// setEditorComponent call, so features that need the TUI are installed here once
// per editor rather than by separate extensions each replacing the editor.
export default function tuiChrome(pi) {
  const pointerSupported = process.env.TERM_PROGRAM?.toLowerCase() === "ghostty"
    || process.env.TERM === "xterm-ghostty";
  let teardown;
  let layoutDisposers = [];
  let toast;
  const uninstall = () => {
    const run = teardown;
    teardown = undefined;
    toast = undefined;
    run?.();
  };

  pi.on("session_start", (_event, ctx) => {
    if (ctx.mode !== "tui") return;
    const previous = ctx.ui.getEditorComponent();
    const getTheme = () => ctx.ui.theme;
    const editorFactory = (tui, theme, keybindings) => {
      uninstall();
      const editor = previous ? previous(tui, theme, keybindings)
        : new CustomEditor(tui, theme, keybindings, { embedWorkingStatus: true });
      const pointer = {};
      const actionToast = createActionToast(tui, getTheme);
      const opener = createNvimOpener({ stat, spawn, feedback: (text, tone, point) => actionToast.show(text, tone, point) });
      const disposers = [() => actionToast.dispose(), () => opener.dispose()];
      try {
        disposers.push(pi.events.on("ui:edit-open", ({ target, point }) => { void opener.open(target, point); }));
        disposers.push(pi.events.on("ui:edit-hover", (point) => { pointer.point = point; }));
        disposers.push(pi.events.on("ui:favicons-ready", () => tui.requestRender()));
        disposers.push(floatAutocompleteAbove(editor, tui, theme, getTheme));
        disposers.push(installCodePanels(getTheme, (code, point) => {
          void copyToClipboard(code).then(
            () => actionToast.show("✓ Copied", "success", point),
            (error) => ctx.ui.notify(error.message, "error"),
          );
        }, (point) => { pointer.point = point; }));
        disposers.push(installLinkHover(tui, getTheme, pointerSupported, pointer));
      } catch (error) {
        disposeAll("tui-chrome", disposers.toReversed());
        throw error;
      }
      toast = actionToast;
      teardown = () => disposeAll("tui-chrome", disposers.toReversed());
      return editor;
    };
    bindInteractiveLayout(() => ctx.ui.setEditorComponent(editorFactory), (chat, root, editorContainer) => {
      disposeAll("tui-chrome", layoutDisposers);
      layoutDisposers = [];
      try {
        layoutDisposers.push(compactEditorDock(root, editorContainer));
        layoutDisposers.push(installTranscript(chat, getTheme));
      } catch (error) {
        disposeAll("tui-chrome", layoutDisposers);
        layoutDisposers = [];
        throw error;
      }
    });
  });
  pi.on("session_shutdown", () => {
    disposeAll("tui-chrome", [uninstall, ...layoutDisposers]);
    layoutDisposers = [];
  });

  pi.registerCommand("copy-code", {
    description: "Copy a code block from the latest assistant message",
    handler: async (_args, ctx) => {
      if (ctx.mode !== "tui") throw new Error("copy-code requires interactive mode");
      const entry = ctx.sessionManager.getBranch().findLast((item) => item.type === "message"
        && item.message.role === "assistant" && item.message.content.some((part) => part.type === "text"));
      if (!entry) throw new Error("copy-code: no assistant text message in this branch");
      const blocks = codeBlocks(entry.message.content.filter((part) => part.type === "text").map((part) => part.text).join("\n"));
      if (!blocks.length) throw new Error("copy-code: the latest assistant message has no code blocks");
      const options = blocks.map(({ code, language }, index) => `${index + 1}. ${language ?? ""} — ${replaceControlCharacters(code.split("\n")[0])}`);
      const selected = blocks.length === 1 ? options[0] : await ctx.ui.select("Copy code block", options);
      if (selected === undefined) return;
      const currentToast = toast;
      if (!currentToast) throw new Error("copy-code: toast UI is not initialized");
      await copyToClipboard(blocks[options.indexOf(selected)].code);
      currentToast.show("✓ Copied", "success");
    },
  });
}
