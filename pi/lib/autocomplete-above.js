import { TuiMainScreen, truncateToWidth } from "@earendil-works/pi-tui";
import { disposeAll, patch } from "./prototype-patch.js";

// Reapply faint after ANSI style resets while retaining the text's colors.
// Faint fades only foregrounds, but a powerline separator's foreground stands
// in for a segment background, so keep separators at normal intensity.
export function dimBackdropLine(line) {
  if (!line || line.includes("\x1b_G") || line.includes("\x1b]1337;File=")) return line;
  return "\x1b[2m" + line.replace(/\x1b\[[0-9;:]*m/g, "$&\x1b[2m")
    .replace(/[-]/g, "\x1b[22m$&\x1b[2m") + "\x1b[22m";
}

// Pi 1.5 appends autocomplete rows to the editor. Extract them into an overlay
// so neither the editor nor the transcript changes height when the menu opens.
// renderedAutocompleteHeight is internal: recheck this adapter after upgrades.
export function floatAutocompleteAbove(editor, tui, theme) {
  if (!("renderedAutocompleteHeight" in editor)) {
    throw new Error("autocomplete-above: editor.renderedAutocompleteHeight is unavailable");
  }
  let handle;
  let menuOptions;
  let editorHeight = 0;
  let menuLines = [];
  let editorContainer;
  let restoreContainer;
  let dialog;
  let dialogHandle;
  let dialogOptions;
  let disposed = false;
  const hasEditorFocus = () => tui.getFocusedComponent() === editor;
  const contains = (component, target) => component === target
    || (Array.isArray(component.children) && component.children.some((child) => contains(child, target)));
  const hideMenu = () => {
    menuLines = [];
    handle?.hide();
    handle = undefined;
    menuOptions = undefined;
  };
  const hideDialog = () => {
    dialog = undefined;
    dialogHandle?.hide();
    dialogHandle = undefined;
    dialogOptions = undefined;
  };
  // Both regular and fullscreen renderers inherit this compositor. Hook the
  // shared method, guarded to this TUI, so replacing the renderer preserves it.
  // Dimming the base screen before Pi composites the menu leaves the menu bright.
  const restoreCompositor = patch("autocomplete-above", Object.getPrototypeOf(TuiMainScreen.prototype), {
    replace: {
      compositeOverlays: (compositeOverlays) => function (lines, width, height) {
        if (disposed || this.children !== tui.children) {
          return compositeOverlays.call(this, lines, width, height);
        }
        // The editor may be unmounted without being rendered again (e.g. /model).
        if (!hasEditorFocus()) hideMenu();
        // Calculate positions from the actual screen being composited. Regular
        // mode need not fill the terminal, unlike the fullscreen viewport.
        const below = rowsAfter(tui, width, editorContainer ?? editor) ?? 2;
        const top = lines.length - below - editorHeight - Math.max(0, lines.length - height);
        const place = (options, panelHeight) => {
          if (!options) return;
          const afterEditor = top + editorHeight;
          const row = top >= panelHeight ? top - panelHeight
            : afterEditor + panelHeight <= height ? afterEditor : 0;
          options.row = Math.max(0, Math.min(row, height - panelHeight));
        };
        place(menuOptions, menuLines.length + 2);
        if (dialog) place(dialogOptions, dialog.render(Math.max(1, width - 4)).length + 2);
        const active = (menuLines.length && handle && !handle.isHidden())
          || (dialog && dialogHandle && !dialogHandle.isHidden());
        return compositeOverlays.call(this, active ? lines.map(dimBackdropLine) : lines, width, height);
      },
    },
  });
  const border = (text) => theme.borderColor(text);
  function frame(items, width) {
    if (width < 5) return items.map(line => truncateToWidth(line, width, "", true));
    return [
      border(`╭${"─".repeat(width - 2)}╮`),
      ...items.map(line => border("│") + " " + truncateToWidth(line, width - 4, "", true) + " " + border("│")),
      border(`╰${"─".repeat(width - 2)}╯`),
    ];
  }
  const overlay = {
    render(width) {
      if (width < 5) return menuLines.map(line => truncateToWidth(line, width, "", true));
      return frame(editor.autocompleteList.render(width - 4), width);
    },
    invalidate() {},
    handleMouse(event) {
      const framed = event.width >= 5;
      if (framed && (event.y === 0 || event.y > menuLines.length || event.x < 2 || event.x >= event.width - 2)) {
        return { handled: true, focus: false };
      }
      const padding = editor.getPaddingX();
      const result = editor.handleMouse({
        ...event,
        x: event.x - (framed ? 2 : 0) + padding,
        y: editorHeight + event.y - (framed ? 1 : 0),
        width: event.width - (framed ? 4 : 0) + 2 * padding,
      });
      // The overlay is noncapturing; keyboard focus remains with the editor.
      return result ? { ...result, focus: false } : undefined;
    },
  };
  const dialogOverlay = {
    render(width) {
      return dialog ? frame(dialog.render(Math.max(1, width - 4)), width) : [];
    },
    invalidate() {},
    handleMouse(event) {
      if (!dialog || event.y < 1 || event.x < 2 || event.x >= event.width - 2) {
        return { handled: true, focus: false };
      }
      const result = dialog.handleMouse?.({
        ...event, x: event.x - 2, y: event.y - 1,
        width: Math.max(1, event.width - 4), height: Math.max(0, event.height - 2),
      });
      return result ? { ...result, focus: false } : { handled: true, focus: false };
    },
  };

  function findEditorContainer(component) {
    if (!Array.isArray(component.children)) return undefined;
    if (component.children.includes(editor)) return component;
    for (const child of component.children) {
      const found = findEditorContainer(child);
      if (found) return found;
    }
    return undefined;
  }
  function installDialogAdapter() {
    if (editorContainer) return;
    editorContainer = findEditorContainer(tui);
    if (!editorContainer) return;
    restoreContainer = patch("autocomplete-above", editorContainer, {
      replace: {
        // The container's native mouse cache describes its previous editor. While
        // a selector floats above it, clicks on the backing editor must not focus
        // that unmounted editor; selector clicks are dispatched by the overlay.
        handleMouse: (handleMouse) => function (event) {
          return dialog ? { handled: true, focus: false } : handleMouse.call(this, event);
        },
        render: (render) => function (width) {
          const [child] = this.children;
          // Pi's native selectors and extension dialogs take this editor's place
          // and its focus. Keep their handlers, but paint them as a floating dialog.
          if (this.children.length !== 1 || child === editor || !contains(child, tui.getFocusedComponent())) {
            hideDialog();
            return render.call(this, width);
          }
          hideMenu();
          editor.cancelAutocomplete();
          dialog = child;
          const backing = editor.render(width);
          editorHeight = backing.length;
          if (!dialogHandle) {
            dialogOptions = { row: 0, col: 0, width: "100%", nonCapturing: true };
            dialogHandle = tui.showOverlay(dialogOverlay, dialogOptions);
          }
          return backing;
        },
      },
    });
  }

  // Count the actual widgets/footer below this editor, including custom footers.
  function rowsAfter(component, width, target = editor) {
    const children = component.children;
    if (!Array.isArray(children)) return undefined;
    for (let i = 0; i < children.length; i++) {
      const child = children[i];
      const nested = child === target ? 0 : rowsAfter(child, width, target);
      if (nested !== undefined) {
        return nested + children.slice(i + 1).reduce((n, item) => n + item.render(width).length, 0);
      }
    }
    return undefined;
  }

  const restoreEditor = patch("autocomplete-above", editor, {
    replace: {
      render: (render) => function (width) {
        installDialogAdapter();
        const lines = render.call(this, width);
        const height = this.renderedAutocompleteHeight;
        const menuOpen = Number.isInteger(height) && height > 0 && height <= lines.length - 3;
        editorHeight = menuOpen ? lines.length - height : lines.length;
        if (!menuOpen || !hasEditorFocus()) {
          hideMenu();
          return lines.slice(0, editorHeight);
        }
        menuLines = lines.slice(editorHeight);
        if (!handle) {
          menuOptions = { row: 0, col: 0, width: "100%", nonCapturing: true };
          handle = tui.showOverlay(overlay, menuOptions);
        }
        return lines.slice(0, editorHeight);
      },
    },
  });

  return () => {
    disposed = true;
    hideMenu();
    hideDialog();
    disposeAll("autocomplete-above", [restoreContainer, restoreEditor, restoreCompositor].filter(Boolean));
  };
}
