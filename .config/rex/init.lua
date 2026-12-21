-- Rex configuration (~/.config/rex/init.lua)

local home = assert(os.getenv("HOME"), "HOME is not set")
local pickers_dir = home .. "/.config/rex/pickers"
local anchor = dofile(pickers_dir .. "/anchor.lua")

local SHELLS = {
  zsh = true, bash = true, sh = true, fish = true,
  dash = true, ash = true, ksh = true, nu = true,
}

rex.action({
  name = "insert_path",
  title = "Insert path",
  run = function(ctx)
    if ctx.server and #ctx.server > 0 then
      rex.client.queue("pane.insert_path")
      return
    end
    local sid = assert(ctx.session_id, "insert_path: missing session_id")
    local bid = assert(ctx.block_id, "insert_path: missing block_id")

    local target = anchor.measure_target(sid, bid, 11, 66, 0)
    if target.label == "Insert Path" then
      return
    end

    local proc, pe = rex.call("com.superlogical.terminal.process", {
      session_id = sid,
      block_id = bid,
      args = {},
    })
    assert(proc, "insert_path: terminal.process failed: " .. tostring(pe))

    local target_home = proc.home or home
    local fg = proc.foreground
    local child = proc.child
    local cwd = (fg and fg.cwd) or (child and child.cwd) or target_home

    local modes = rex.call("com.superlogical.terminal.modes", {
      session_id = sid,
      block_id = bid,
      args = {},
    })
    local screen = (modes and modes.screen) or "primary"
    local is_shell = (screen == "primary") and fg and SHELLS[fg.name] == true

    local layer, le = rex.call("session.new_layer", {
      session_id = sid,
      window_id = target.window_id,
      bounds = target.bounds,
      focus = true,
      layout = {
        block = {
          label = "Insert Path",
          flavor = "com.superlogical.terminal.shell",
          options = {
            shell = "none",
            cwd = cwd,
            size = target.size,
            command = {
              pickers_dir .. "/insert-path",
              sid,
              bid,
              is_shell and "shell" or "raw",
              target_home,
            },
          },
        },
      },
    })
    assert(layer and layer.layer_id, "insert_path: session.new_layer failed: " .. tostring(le))
  end,
})

rex.bind("alt+i", "insert_path")

-- === Panes ===

-- Focus (keeps default ctrl+alt+arrows)
rex.bind("alt+h", "pane.focus", { direction = "left" })
rex.bind("alt+j", "pane.focus", { direction = "down" })
rex.bind("alt+k", "pane.focus", { direction = "up" })
rex.bind("alt+l", "pane.focus", { direction = "right" })

-- Swap / move
rex.bind("alt+shift+h", "pane.move", { direction = "left" })
rex.bind("alt+shift+j", "pane.move", { direction = "down" })
rex.bind("alt+shift+k", "pane.move", { direction = "up" })
rex.bind("alt+shift+l", "pane.move", { direction = "right" })

-- Resize submode (Esc / Enter / q to exit)
rex.mode("resize", { exclusive = true })
rex.bind("alt+r", "client.mode.enter", { name = "resize" })
rex.bind("resize/h", "pane.resize", { direction = "left" })
rex.bind("resize/j", "pane.resize", { direction = "down" })
rex.bind("resize/k", "pane.resize", { direction = "up" })
rex.bind("resize/l", "pane.resize", { direction = "right" })
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")
rex.bind("resize/q", "client.mode.exit")
rex.bind("resize/escape", "client.mode.exit")

-- Split (replaces default ctrl+shift+d / ctrl+alt+d)
rex.unbind("ctrl+shift+d")
rex.unbind("ctrl+alt+d")
rex.bind("alt+d", "pane.split", { direction = "best_fit" })
rex.bind("alt+v", "pane.split", { direction = "right" })
rex.bind("alt+s", "pane.split", { direction = "down" })

-- Zoom (replaces default ctrl+shift+enter)
rex.unbind("ctrl+shift+enter")
rex.bind("alt+f", "pane.zoom")

-- Close (keeps default ctrl+shift+w) & undo close
rex.bind("alt+x", "client.close")
rex.bind("alt+z", "client.undo_close")

-- === Tabs ===

-- New tab (keeps default ctrl+shift+t)
rex.bind("alt+t", "client.tab.new")

-- Prev / next tab across sessions (keeps default ctrl+tab / ctrl+shift+tab)
rex.bind("alt+[", "client.tab.previous_global")
rex.bind("alt+]", "client.tab.next_global")

-- Goto tab 1-9
for i = 1, 9 do
  rex.bind("alt+" .. i, "client.tab.goto", { index = i })
end

-- === Sessions & Navigation ===

-- Switch session (unbinds ctrl+k so Neovim/fzf/Zsh keep it)
rex.unbind("ctrl+k")
rex.bind("alt+p", "session.switch")

-- Previous focus (pane / tab / session)
rex.bind("alt+o", "client.focus_history.reverse")

-- Commands palette (keeps default ctrl+shift+p)
rex.bind("alt+space", "client.palette.toggle")

-- Sidebar (keeps default ctrl+shift+b)
rex.bind("alt+e", "client.sidebar.toggle")

-- === Floating layers ===

rex.bind("alt+n", "pane.new_floating")
rex.bind("alt+shift+f", "pane.float")
rex.bind("alt+shift+t", "pane.return_to_tiles")
rex.bind("alt+m", "pane.minimize_layer")
rex.bind("alt+shift+m", "pane.restore_layer")
