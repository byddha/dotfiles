-- Reusable popover Picker controller (state, scrolling, keyboard/mouse dispatch).
-- Visual layout and drawing are fully delegated to theme.lua.

local mp = require("mp")
local gfx = require("gfx")
local theme = require("theme")

local M = {}

local canvas = gfx.create_canvas(43)

local KEY_BINDINGS = {
    "ui_picker_esc",
    "ui_picker_bs",
    "ui_picker_up",
    "ui_picker_down",
    "ui_picker_k",
    "ui_picker_j",
    "ui_picker_pgup",
    "ui_picker_pgdn",
    "ui_picker_enter",
    "ui_picker_senter",
}

local st = {
    open = false,
    id = nil,
    provider = nil,
    anchor = nil,
    data = nil,
    stack = {},
    on_change = nil,

    bounds = { vx = 0, vy = 0, vw = 1280, vh = 720, osd_w = 1280, osd_h = 720, sc = 1.0 },
    rect = { x = 0, y = 0, w = 0, h = 0, r = 16, sc = 1.0 },
    list_rect = { x = 0, y = 0, w = 0, h = 0 },

    vis = 0.0,
    target_vis = 0.0,
    scroll = 0.0,
    target_scroll = 0.0,
    max_scroll = 0.0,

    hovered_row = nil,
    hovered_action = nil,
    hovered_footer = nil,
    focused_row = nil,

    row_rects = {},
    action_rects = {},
    footer_rects = {},
    slider_rects = {},
    drag_slider = nil,

    keys_bound = false,
    dirty = false,
}

local function notify()
    st.dirty = true
    if st.on_change then
        st.on_change()
    end
end

local function relayout()
    if not st.data then return end
    local geo = theme.layout_picker(st.bounds, st.anchor, st.data)
    st.rect = geo.rect
    st.list_rect = geo.list_rect
    st.max_scroll = geo.max_scroll
    st.target_scroll = gfx.clamp(st.target_scroll, 0, st.max_scroll)
    st.scroll = gfx.clamp(st.scroll, 0, st.max_scroll)
end

local function scroll_row_into_view(idx)
    if not st.data or not st.data.items or not idx then return end
    local y, rh = theme.picker_row_offset(st.data.items, idx, st.rect.sc or 1.0)
    if y < st.target_scroll then
        st.target_scroll = y
    elseif y + rh > st.target_scroll + st.list_rect.h then
        st.target_scroll = (y + rh) - st.list_rect.h
    end
    st.target_scroll = gfx.clamp(st.target_scroll, 0, st.max_scroll)
end

local function bind_keys(active)
    if st.keys_bound == active then return end
    st.keys_bound = active
    if active then
        mp.add_forced_key_binding("ESC", "ui_picker_esc", function() M.close() end)
        mp.add_forced_key_binding("BS", "ui_picker_bs", function() M.back() end)
        mp.add_forced_key_binding("UP", "ui_picker_up", function() M.move_focus(-1) end, { repeatable = true })
        mp.add_forced_key_binding("DOWN", "ui_picker_down", function() M.move_focus(1) end, { repeatable = true })
        mp.add_forced_key_binding("k", "ui_picker_k", function() M.move_focus(-1) end, { repeatable = true })
        mp.add_forced_key_binding("j", "ui_picker_j", function() M.move_focus(1) end, { repeatable = true })
        mp.add_forced_key_binding("PGUP", "ui_picker_pgup", function() M.move_focus(-5) end, { repeatable = true })
        mp.add_forced_key_binding("PGDWN", "ui_picker_pgdn", function() M.move_focus(5) end, { repeatable = true })
        mp.add_forced_key_binding("ENTER", "ui_picker_enter", function() M.activate_focused(false) end)
        mp.add_forced_key_binding("Shift+ENTER", "ui_picker_senter", function() M.activate_focused(true) end)
    else
        for _, name in ipairs(KEY_BINDINGS) do
            mp.remove_key_binding(name)
        end
    end
end

local function load_provider(id, provider, anchor_rect)
    st.id = id
    st.provider = provider
    st.anchor = anchor_rect
    st.hovered_row = nil
    st.hovered_action = nil
    st.hovered_footer = nil
    st.row_rects = {}
    st.action_rects = {}
    st.footer_rects = {}
    st.slider_rects = {}
    st.drag_slider = nil
    st.scroll = 0
    st.target_scroll = 0
    st.data = provider()
    relayout()

    st.focused_row = nil
    if st.data and st.data.items then
        for i, item in ipairs(st.data.items) do
            if item.selected then
                st.focused_row = i
                scroll_row_into_view(i)
                st.scroll = st.target_scroll
                break
            end
        end
    end
end

function M.set_on_change(cb)
    st.on_change = cb
end

function M.set_bounds(bounds)
    st.bounds = bounds
    if st.data then
        relayout()
        st.dirty = true
    end
end

function M.is_open()
    return st.open
end

function M.is_visible()
    return st.open or st.vis > 0.005
end

function M.active_id()
    if not st.open then return nil end
    return (#st.stack > 0) and st.stack[1].id or st.id
end

function M.open(id, provider, anchor_rect)
    st.stack = {}
    st.open = true
    st.target_vis = 1.0
    load_provider(id, provider, anchor_rect)
    bind_keys(true)
    notify()
end

function M.push(id, provider)
    if not st.open then return end
    st.stack[#st.stack + 1] = { id = st.id, provider = st.provider }
    load_provider(id, provider, st.anchor)
    notify()
end

function M.back()
    if not st.open then return end
    if #st.stack == 0 then
        M.close()
        return
    end
    local prev = table.remove(st.stack)
    load_provider(prev.id, prev.provider, st.anchor)
    notify()
end

function M.close(immediate)
    if immediate then
        st.vis = 0
        gfx.hide_canvas(canvas)
    end
    if not st.open then return end
    st.open = false
    st.target_vis = 0.0
    st.stack = {}
    st.hovered_row = nil
    st.hovered_action = nil
    st.hovered_footer = nil
    st.drag_slider = nil
    bind_keys(false)
    notify()
end

function M.toggle(id, provider, anchor_rect)
    if st.open and M.active_id() == id then
        M.close()
    else
        M.open(id, provider, anchor_rect)
    end
end

function M.refresh()
    if not st.open or not st.provider then return end
    st.data = st.provider()
    st.row_rects = {}
    st.action_rects = {}
    st.footer_rects = {}
    st.slider_rects = {}
    relayout()
    notify()
end

function M.move_focus(delta)
    if not st.open or not st.data or not st.data.items or #st.data.items == 0 then return end
    local n = #st.data.items
    local cur = st.focused_row or st.hovered_row or (delta > 0 and 0 or (n + 1))
    st.focused_row = gfx.clamp(cur + delta, 1, n)
    scroll_row_into_view(st.focused_row)
    notify()
end

local function quantize_slider(s, raw)
    local step = s.step or 1
    local val = gfx.clamp(raw, s.min, s.max)
    val = math.floor(val / step + 0.5) * step
    val = gfx.clamp(val, s.min, s.max)
    if math.abs(val) < 1e-6 then val = 0 end
    return val
end

local function apply_slider_x(mx)
    local ds = st.drag_slider
    if not ds or not st.open or not st.data or not st.data.items then return end
    local item = st.data.items[ds.row]
    local s = item and item.slider
    if not s or not s.on_change then return end

    local pct = gfx.clamp((mx - ds.x) / math.max(1, ds.w), 0, 1)
    local def = s.default or 0
    local def_pct = (def - s.min) / math.max(1e-6, s.max - s.min)
    local val
    if math.abs(pct - def_pct) <= 0.025 then
        val = def
    else
        val = quantize_slider(s, s.min + pct * (s.max - s.min))
    end
    if val ~= s.value then
        s.on_change(val)
    end
end

function M.handle_drag(mx)
    if not st.drag_slider then return end
    apply_slider_x(mx)
end

function M.end_drag()
    if st.drag_slider then
        st.drag_slider = nil
        notify()
    end
end

function M.activate_focused(secondary)
    if not st.open or not st.data or not st.data.items then return end
    local idx = st.focused_row or st.hovered_row
    local item = idx and st.data.items[idx]
    if not item then return end

    local prev_id = st.id
    if secondary and item.on_secondary then
        item.on_secondary(item)
    elseif item.on_select then
        item.on_select(item)
    end
    if not st.open or st.id ~= prev_id then
        return
    end
    if item.keep_open or st.data.keep_open then
        M.refresh()
    else
        M.close()
    end
end

local function clear_hover()
    if st.hovered_row ~= nil or st.hovered_action ~= nil or st.hovered_footer ~= nil then
        st.hovered_row = nil
        st.hovered_action = nil
        st.hovered_footer = nil
        notify()
    end
end

function M.handle_mouse_move(mx, my, hover)
    if not st.open or not hover or not gfx.in_rect(mx, my, st.rect) then
        clear_hover()
        return false
    end

    local prev_r, prev_a, prev_f = st.hovered_row, st.hovered_action, st.hovered_footer
    st.hovered_row = nil
    st.hovered_action = nil
    st.hovered_footer = nil

    for _, fr in ipairs(st.footer_rects) do
        if gfx.in_rect(mx, my, fr) then
            st.hovered_footer = fr.key
            break
        end
    end

    if not st.hovered_footer and gfx.in_rect(mx, my, st.list_rect) then
        for _, ar in ipairs(st.action_rects) do
            if gfx.in_rect(mx, my, ar) then
                st.hovered_action = { row = ar.row, action_id = ar.action_id }
                st.hovered_row = ar.row
                break
            end
        end
        if not st.hovered_row then
            for _, rr in ipairs(st.row_rects) do
                if gfx.in_rect(mx, my, rr) then
                    st.hovered_row = rr.row
                    break
                end
            end
        end
    end

    local a_same = (prev_a == nil and st.hovered_action == nil)
        or (prev_a ~= nil and st.hovered_action ~= nil
            and prev_a.row == st.hovered_action.row
            and prev_a.action_id == st.hovered_action.action_id)
    if prev_r ~= st.hovered_row or not a_same or prev_f ~= st.hovered_footer then
        notify()
    end
    return true
end

function M.handle_click(btn, mx, my)
    if not st.open then return "none" end
    if not gfx.in_rect(mx, my, st.rect) then
        return "outside"
    end

    -- Refresh hit-testing at click coordinates (guards against wheel/keyboard scroll or list refresh)
    M.handle_mouse_move(mx, my, true)

    if btn == "left" and st.hovered_footer then
        for _, fr in ipairs(st.footer_rects) do
            if fr.key == st.hovered_footer then
                local f = fr.btn
                if f and not f.disabled and f.on_click then
                    local prev_id = st.id
                    f.on_click()
                    if st.open and st.id == prev_id then
                        M.refresh()
                    end
                end
                return "consumed"
            end
        end
    end

    if btn == "left" and st.hovered_action and st.data and st.data.items then
        local item = st.data.items[st.hovered_action.row]
        if item and item.on_action then
            local prev_id = st.id
            item.on_action(item, st.hovered_action.action_id)
            if st.open and st.id == prev_id then
                if item.keep_open or st.data.keep_open then
                    M.refresh()
                else
                    M.close()
                end
            end
        end
        return "consumed"
    end

    if st.hovered_row and st.data and st.data.items then
        local item = st.data.items[st.hovered_row]
        if item then
            st.focused_row = st.hovered_row
            if item.slider then
                if btn == "right" and item.slider.on_change then
                    item.slider.on_change(item.slider.default or 0)
                    return "consumed"
                elseif btn == "left" then
                    for _, sr in ipairs(st.slider_rects) do
                        if sr.row == st.hovered_row then
                            st.drag_slider = { row = sr.row, x = sr.x, w = sr.w }
                            apply_slider_x(mx)
                            notify()
                            return "drag"
                        end
                    end
                end
                return "consumed"
            end
            local prev_id = st.id
            if btn == "right" and item.on_secondary then
                item.on_secondary(item)
            elseif btn == "left" and item.on_select then
                item.on_select(item)
            else
                return "consumed"
            end
            if st.open and st.id == prev_id then
                if item.keep_open or st.data.keep_open then
                    M.refresh()
                else
                    M.close()
                end
            end
        end
        return "consumed"
    end

    return "consumed"
end

function M.handle_wheel(dir, mx, my)
    if not st.open or not gfx.in_rect(mx, my, st.rect) then
        return false
    end
    if st.max_scroll > 0 then
        local step = math.floor(48 * (st.rect.sc or 1.0))
        st.target_scroll = gfx.clamp(st.target_scroll - dir * step, 0, st.max_scroll)
        M.handle_mouse_move(mx, my, true)
        notify()
    end
    return true
end

function M.update(dt)
    local prev_v = st.vis
    if st.target_vis > st.vis then
        st.vis = math.min(st.target_vis, st.vis + (dt / 0.21))
    elseif st.target_vis < st.vis then
        st.vis = math.max(st.target_vis, st.vis - (dt / 0.14))
    end

    local prev_s = st.scroll
    st.scroll = gfx.lerp(st.scroll, st.target_scroll, 1.0 - math.exp(-18.0 * dt))
    if math.abs(st.scroll - st.target_scroll) < 0.3 then
        st.scroll = st.target_scroll
    end

    local anim = (st.vis ~= st.target_vis) or (prev_v ~= st.vis)
        or (st.scroll ~= st.target_scroll) or (prev_s ~= st.scroll)
    if anim then
        st.dirty = true
    end
    return anim or st.dirty
end

function M.render()
    if st.vis <= 0.005 or not st.data then
        gfx.hide_canvas(canvas)
        st.dirty = false
        return
    end
    if not st.dirty then
        return
    end

    theme.draw_picker(canvas, st, st.vis)
    st.dirty = false
end

function M.destroy()
    bind_keys(false)
    gfx.destroy_canvas(canvas)
end

return M
