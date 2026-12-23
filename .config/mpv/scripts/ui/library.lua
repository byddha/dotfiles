local mp = require("mp")
local gfx = require("gfx")
local catalog = require("catalog")
local view = require("library_view")
local posters = require("posters")

local M = {}
local state, on_visibility
local actions = {}

-- Ignore pointer jitter after a key press or a change of content. Clicks
-- always hit-test the live pointer, even while hover is suspended.
local function anchor_pointer()
    state.anchor_x, state.anchor_y = mp.get_mouse_pos()
end

local function reveal_selection()
    local row = math.floor((state.index - 1) / state.columns)
    state.offset = gfx.clamp(state.offset, row - state.rows + 1, row)
end

local function refresh(reveal)
    if not state.columns then return end -- waiting for a video output
    view.layout(state)
    if reveal then reveal_selection() end
    anchor_pointer()
    view.draw(state)
end

local function resize()
    if state and view.resize(mp.get_osd_size()) then
        state.grid_offset = nil -- the previous grid may no longer fit
        view.layout(state)
        reveal_selection()
        anchor_pointer()
        view.draw(state)
    end
end

local function filter()
    state.select_all = false
    state.items = catalog.filter(state.all, state.tab, state.query)
    state.index, state.offset = 1, 0
    refresh()
end

local function close()
    if not state then return end
    for _, name in ipairs(state.bindings) do mp.remove_key_binding(name) end
    local paused = state.paused
    state = nil
    view.destroy()
    on_visibility(false)
    mp.set_property_bool("pause", paused)
end
actions.close = close

local function play(file)
    if not file then return end
    local current = mp.get_property("path")
    if not current or mp.command_native({"normalize-path", current}) ~= file.path then
        if current and mp.get_property_bool("save-position-on-quit") then
            mp.commandv("write-watch-later-config")
        end
        if file.restart then
            mp.commandv("loadfile", file.path, "replace", -1, "start=0")
        else
            mp.commandv("loadfile", file.path, "replace")
        end
    end
    state.paused = false
    close()
end

function actions.resume()
    local item = state.show or state.items[state.index]
    if item then play(item.resume or item.files[1]) end
end

function actions.select(index)
    if state.show then return play(state.show.files[index]) end
    local item = state.items[index]
    if not item then return end
    if item.category.movie and #item.files == 1 then return play(item.files[1]) end

    state.show, state.typing, state.select_all = item, false, false
    state.grid_index, state.grid_offset = index, state.offset
    state.index, state.offset = 1, 0
    for i, file in ipairs(item.files) do
        if file == item.resume then state.index = i; break end
    end
    refresh(true)
end

function actions.back()
    if state.show then
        state.show = nil
        state.index, state.offset = state.grid_index, state.grid_offset or 0
        refresh(state.grid_offset == nil)
    elseif state.typing or state.query ~= "" then
        state.typing, state.query = false, ""
        filter()
    else
        close()
    end
end

function actions.tab(index)
    if state.show then return end
    state.tab, state.typing = index, false
    filter()
end

function actions.search()
    if state.show or (state.typing and not state.select_all) then return end
    state.typing, state.select_all = true, false
    refresh()
end

function actions.clear()
    state.query, state.typing = "", true
    filter()
end

local function move(dx, dy)
    if state.show and dx < 0 then return actions.back() end
    if not state.columns or state.count == 0 then return end
    local previous, offset = state.index, state.offset
    local columns = state.columns
    local column = (previous - 1) % columns
    if column + dx < 0 or column + dx >= columns then return end

    -- Bound vertical movement to rows that actually contain this column.
    local row = math.floor((previous - 1) / columns)
    local last = math.floor((state.count - 1 - column) / columns)
    local target = gfx.clamp(row + dy, 0, last) * columns + column + dx + 1
    if target == previous or target > state.count then return end

    local was_typing = state.typing
    state.typing, state.select_all = false, false
    state.index = target
    reveal_selection()
    anchor_pointer()
    local same_page = not was_typing and state.offset == offset
    view.draw(state, same_page and previous)
end

local function highlight(hit)
    if not hit or hit.action ~= "select" or hit.index == state.index then return end
    local previous = state.index
    state.index = hit.index
    view.draw(state, previous)
end

local function scroll(direction)
    if not state.columns then return end
    anchor_pointer()
    local offset = gfx.clamp(state.offset + direction, 0, state.max_offset)
    if offset == state.offset then return end

    -- Move the viewport independently of selection. Keep the same screen
    -- slot under the pointer, or the selected slot when over a gap.
    local hit = view.hit(state.anchor_x, state.anchor_y)
    local index = hit and hit.action == "select" and hit.index or state.index
    local shift = (offset - state.offset) * state.columns
    state.offset = offset
    state.index = math.min(index + shift, state.count)
    view.draw(state)

    -- Scrolling up from a short final row can put a card in an empty slot.
    if not hit and direction < 0 then highlight(view.hit(state.anchor_x, state.anchor_y)) end
end

function M.hover(x, y)
    if state.anchor_x then
        local dx, dy = x - state.anchor_x, y - state.anchor_y
        if dx * dx + dy * dy < 25 then return end
        state.anchor_x, state.anchor_y = nil, nil
    end
    highlight(view.hit(x, y))
end

local function click()
    local hit = view.hit(mp.get_mouse_pos())
    if hit then actions[hit.action](hit.index) end
end

local function select_all()
    if state.show then return end
    state.typing, state.select_all = true, state.query ~= ""
    refresh()
end

local function insert(text)
    state.typing = true
    state.query = state.select_all and text or state.query .. text
    filter()
end

local function paste()
    if state.show then return end
    mp.commandv("update-clipboard", "text", 100)
    local text = mp.get_property("clipboard/text")
    if text and text ~= "" then insert((text:gsub("[%c]+", " "))) end
end

local function space()
    if state.typing then insert(" ") else actions.resume() end
end

local function type_key(event)
    if event.event == "up" or not event.key_text then return end
    local text = event.key_text
    if text == "/" then return actions.search() end
    if text == " " then return space() end
    if not state.show then insert(text) end
end

local function backspace(word)
    if state.show or state.query == "" then
        if not word then actions.back() end
        return
    end
    if state.select_all then return actions.clear() end
    state.typing = true
    if word then
        state.query = state.query:gsub("%s+$", ""):gsub("%S+$", "")
    else
        -- Drop the last UTF-8 code point.
        state.query = state.query:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
    end
    filter()
end

local function bind(key, handler, options)
    local name = "library_" .. key
    table.insert(state.bindings, name)
    mp.add_forced_key_binding(key, name, handler, options)
end

local function toggle()
    if state then return close() end
    local items, complete = catalog.scan()
    posters.sync(items, complete)
    state = {
        all = items, tab = 1, query = "", typing = false,
        bindings = {}, paused = mp.get_property_bool("pause", false),
    }
    on_visibility(true)
    mp.set_property_bool("pause", true)
    filter()
    resize()

    local repeatable = { repeatable = true }
    bind("ESC", actions.back)
    bind("MBTN_RIGHT", actions.back)
    bind("MBTN_LEFT", click)
    bind("MBTN_LEFT_DBL", function() end)
    bind("WHEEL_UP", function() scroll(-1) end)
    bind("WHEEL_DOWN", function() scroll(1) end)
    bind("LEFT", function() move(-1, 0) end, repeatable)
    bind("RIGHT", function() move(1, 0) end, repeatable)
    bind("UP", function() move(0, -1) end, repeatable)
    bind("DOWN", function() move(0, 1) end, repeatable)
    bind("PGUP", function() move(0, -(state.rows or 1)) end, repeatable)
    bind("PGDWN", function() move(0, state.rows or 1) end, repeatable)
    bind("TAB", function() actions.tab(state.tab % #catalog.categories + 1) end)
    bind("ENTER", function() actions.select(state.index) end)
    bind("SPACE", space)
    bind("Ctrl+a", select_all)
    bind("Ctrl+v", paste)
    bind("Ctrl+BS", function() backspace(true) end, repeatable)
    bind("BS", function() backspace(false) end, repeatable)
    bind("ANY_UNICODE", type_key, { complex = true, repeatable = true })
end

function M.init(callback)
    on_visibility = callback
    mp.add_key_binding("Ctrl+l", "library", toggle)
    mp.observe_property("osd-dimensions", "native", resize)
    mp.register_event("file-loaded", close)
    mp.register_event("shutdown", function()
        view.destroy()
        posters.clear()
    end)
    mp.observe_property("idle-active", "bool", function(_, idle)
        if idle and not state and mp.get_property("force-window") ~= "no" and mp.get_property("idle") ~= "no" then
            toggle()
        end
    end)
end

return M
