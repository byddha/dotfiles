-- Custom mpv GUI entry point: input routing, animation loop, lifecycle.

local mp = require("mp")

local gfx = require("gfx")
local state = require("state")
local menus = require("menus")
local picker = require("picker")
local thumb = require("thumb")
local theme = require("theme")
local library = require("library")
local progress = require("progress")

local CONFIG = {
    -- Seconds of cursor inactivity before auto-hiding the HUD
    hide_delay = 1.6,
    -- Minimum interval (seconds) between seek commands while dragging the seekbar
    drag_seek_interval = 0.033,
    -- Volume step per mouse wheel tick over volume controls
    volume_wheel_step = 5,
}

local dock_canvas = gfx.create_canvas(40)
local preview_canvas = gfx.create_canvas(42)

local ui = {
    mx = -1,
    my = -1,
    hover = false,
    vis = 0.0,
    target_vis = 0.0,
    spring_pos = 0.0,
    spring_vel = 0.0,
    play_morph = 0.0,
    info_vis = 0.0,
    press_id = nil,
    press_t = 0.0,
    seek_hover = 0.0,
    vol_hover = 0.0,
    dragging = nil,
    drag_seek_pct = nil,
    hovered_id = nil,
    hover_seek_pct = nil,
    active_picker = nil,
    last_activity = 0,
    last_drag_seek = 0,
    bindings_active = false,
    dirty = true,
    layout = nil,
    margins_applied = false,
}

local browsing = false
local anim_timer = nil
local hide_timer = nil
local last_tick = mp.get_time()

local function cancel_hide_timer()
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
end

local function mark_dirty()
    ui.dirty = true
    if not browsing and anim_timer and not anim_timer:is_enabled() then
        last_tick = mp.get_time()
        anim_timer:resume()
    end
end

local function wake()
    ui.last_activity = mp.get_time()
    mark_dirty()
end

local function compute_layout()
    local d = state.data
    if d.osd_w <= 0 or d.osd_h <= 0 then return end
    local vx, vy, vw, vh = state.video_rect()
    local bounds = { vx = vx, vy = vy, vw = vw, vh = vh, osd_w = d.osd_w, osd_h = d.osd_h }
    ui.layout = theme.layout_hud(bounds, d)
    bounds.sc = ui.layout.sc
    picker.set_bounds(bounds)
    -- Force margin offset recalculation on next tick after resize/fullscreen toggle
    ui.margins_applied = nil
end

local function update_margins(active)
    if ui.margins_applied == active then return end
    ui.margins_applied = active

    if active and ui.layout and state.data.osd_h > 0 then
        local osd_h = state.data.osd_h
        local dock = ui.layout.dock
        local b_ratio = gfx.clamp((osd_h - dock.y + 8 * ui.layout.sc) / osd_h, 0, 0.35)

        -- Official mpv OSC protocol: scaled 720p virtual pixels (not saved in watch-later)
        local sub_off = math.floor(b_ratio * 720 + 0.5)
        mp.set_property_number("sub-margin-y-offset", sub_off)
        mp.set_property_number("osd-margin-y-offset", sub_off)
        mp.set_property_native("user-data/osc/margins", { l = 0, r = 0, t = 0, b = b_ratio })
    else
        mp.set_property_number("sub-margin-y-offset", 0)
        mp.set_property_number("osd-margin-y-offset", 0)
        mp.set_property_native("user-data/osc/margins", { l = 0, r = 0, t = 0, b = 0 })
    end
end

-- =========================================================================
-- Input & Hit-Testing
-- =========================================================================

local function hit_test_dock(mx, my)
    if not ui.layout then return nil end
    for _, hb in pairs(ui.layout.hitboxes) do
        if gfx.in_rect(mx, my, hb) then
            return hb.id
        end
    end
    return nil
end

local function is_over_hud(mx, my)
    if not ui.layout then return false end
    return gfx.in_rect(mx, my, ui.layout.dock)
end

local function apply_drag(mx)
    if not ui.layout then return end
    if ui.dragging == "seek" then
        local sb = ui.layout.hitboxes.seek
        local pct = gfx.clamp((mx - sb.x) / sb.w, 0, 1)
        ui.drag_seek_pct = pct
        ui.hover_seek_pct = pct
        local now = mp.get_time()
        if now - ui.last_drag_seek >= CONFIG.drag_seek_interval then
            ui.last_drag_seek = now
            state.seek_pct(pct, false)
        end
    elseif ui.dragging == "vol" then
        local sc = ui.layout.sc or 1.0
        local vs = ui.layout.hitboxes.vol_slider
        local inset = 4 * sc
        local pct = gfx.clamp((mx - (vs.x + inset)) / math.max(1, vs.w - inset * 2), 0, 1)
        state.set_volume(pct * math.max(100, state.data.volume_max))
    elseif ui.dragging == "picker" then
        picker.handle_drag(mx)
    end
end

local function anchor_for(hb)
    return { x = hb.x, y = ui.layout.dock.y, w = hb.w, h = hb.h }
end

local function open_more_menu(anchor)
    local function open_chapters()
        picker.push("chapters", function()
            return menus.chapters(function() picker.back() end)
        end)
    end
    local function open_picture()
        picker.push("picture", function()
            return menus.picture(function() picker.back() end)
        end)
    end
    picker.toggle("more", function()
        return menus.more(open_chapters, open_picture)
    end, anchor)
end

local sync_mouse_bindings

local function update_hover()
    local in_picker = picker.handle_mouse_move(ui.mx, ui.my, ui.hover)
    if in_picker then
        ui.hovered_id = nil
        ui.hover_seek_pct = nil
    else
        ui.hovered_id = ui.hover and hit_test_dock(ui.mx, ui.my) or nil
        if ui.hovered_id == "seek" and ui.layout then
            local sb = ui.layout.hitboxes.seek
            ui.hover_seek_pct = gfx.clamp((ui.mx - sb.x) / sb.w, 0, 1)
        else
            ui.hover_seek_pct = nil
        end
    end
end

local function on_left_btn(event)
    if not ui.layout then return end
    local mx, my = ui.mx, ui.my

    if event.event == "up" then
        if ui.dragging == "seek" and ui.drag_seek_pct then
            state.seek_pct(ui.drag_seek_pct, true)
        elseif ui.dragging == "picker" then
            picker.end_drag()
        end
        ui.dragging = nil
        ui.drag_seek_pct = nil
        update_hover()
        sync_mouse_bindings()
        wake()
        return
    end

    if event.event ~= "down" then return end

    local p_res = picker.handle_click("left", mx, my)
    if p_res == "drag" then
        ui.dragging = "picker"
        wake()
        return
    elseif p_res == "consumed" then
        wake()
        return
    end

    local hit = hit_test_dock(mx, my)
    if p_res == "outside" then
        if hit ~= "sub" and hit ~= "aud" and hit ~= "speed" and hit ~= "more" then
            picker.close()
        end
    end

    if not hit then
        if p_res == "outside" then
            wake()
        end
        return
    end

    if hit ~= "seek" and hit ~= "vol_slider" and hit ~= "time" and hit ~= "info" then
        ui.press_id = hit
        ui.press_t = 1.0
    end

    if hit == "seek" then
        picker.close()
        ui.dragging = "seek"
        ui.last_drag_seek = 0
        apply_drag(mx)
    elseif hit == "vol_slider" then
        ui.dragging = "vol"
        apply_drag(mx)
    elseif hit == "play" then
        state.toggle_pause()
    elseif hit == "time" then
        state.toggle_remaining()
    elseif hit == "undo" then
        if state.data.can_undo then state.undo_seek() end
    elseif hit == "redo" then
        if state.data.can_redo then state.redo_seek() end
    elseif hit == "mute" then
        state.toggle_mute()
    elseif hit == "fs" then
        state.toggle_fullscreen()
    elseif hit == "sub" then
        picker.toggle("subtitles", menus.subtitles, anchor_for(ui.layout.hitboxes.sub))
    elseif hit == "aud" then
        picker.toggle("audio", menus.audio, anchor_for(ui.layout.hitboxes.aud))
    elseif hit == "speed" then
        picker.toggle("speed", menus.speed, anchor_for(ui.layout.hitboxes.speed))
    elseif hit == "more" then
        open_more_menu(anchor_for(ui.layout.hitboxes.more))
    end

    wake()
end

local function on_right_btn(event)
    if event.event ~= "down" then return end
    if picker.handle_click("right", ui.mx, ui.my) == "consumed" then
        wake()
        return
    end
    if picker.is_open() then
        picker.close()
        wake()
    end
end

local function on_wheel(dir)
    if picker.handle_wheel(dir, ui.mx, ui.my) then
        wake()
        return
    end
    local hit = hit_test_dock(ui.mx, ui.my)
    if hit == "vol_slider" or hit == "mute" then
        state.step_volume(dir * CONFIG.volume_wheel_step)
        wake()
    end
end

local function set_mouse_bindings(active)
    if ui.bindings_active == active then return end
    ui.bindings_active = active
    if active then
        mp.add_forced_key_binding("MBTN_LEFT", "ui_mbtn_left", on_left_btn, { complex = true })
        mp.add_forced_key_binding("MBTN_LEFT_DBL", "ui_mbtn_left_dbl", function() end)
        mp.add_forced_key_binding("MBTN_RIGHT", "ui_mbtn_right", on_right_btn, { complex = true })
        mp.add_forced_key_binding("WHEEL_UP", "ui_wheel_up", function() on_wheel(1) end)
        mp.add_forced_key_binding("WHEEL_DOWN", "ui_wheel_down", function() on_wheel(-1) end)
    else
        mp.remove_key_binding("ui_mbtn_left")
        mp.remove_key_binding("ui_mbtn_left_dbl")
        mp.remove_key_binding("ui_mbtn_right")
        mp.remove_key_binding("ui_wheel_up")
        mp.remove_key_binding("ui_wheel_down")
    end
end

sync_mouse_bindings = function()
    local visible = ui.vis > 0.01 or picker.is_visible()
    local over = ui.hover and is_over_hud(ui.mx, ui.my)
    set_mouse_bindings(visible and (over or picker.is_open() or ui.dragging ~= nil))
end

-- =========================================================================
-- Animation & Render Loop (killed completely when idle)
-- =========================================================================

local function tick()
    if not ui.layout then
        compute_layout()
    end

    local now = mp.get_time()
    local dt = gfx.clamp(now - last_tick, 0.001, 0.05)
    last_tick = now

    local over_picker = picker.is_open() and ui.hover
    local over_hud = ui.hover and (is_over_hud(ui.mx, ui.my) or ui.dragging ~= nil)
    local recently_active = ui.hover and (now - ui.last_activity) < CONFIG.hide_delay
    ui.target_vis = (over_hud or over_picker or picker.is_open() or recently_active) and 1.0 or 0.0

    local prev_vis = ui.vis
    local k_vis = 1.0 - math.exp((ui.target_vis > ui.vis and -14.0 or -13.0) * dt)
    ui.vis = gfx.lerp(ui.vis, ui.target_vis, k_vis)
    if math.abs(ui.vis - ui.target_vis) < 0.003 then
        ui.vis = ui.target_vis
    end

    -- Damped harmonic spring for dock entrance/exit (sub-stepped for unconditional stability)
    local prev_sp = ui.spring_pos
    local sp_k = ui.target_vis > 0.5 and 340.0 or 420.0
    local sp_c = ui.target_vis > 0.5 and 21.0 or 36.0
    local rem_dt = dt
    while rem_dt > 0 do
        local step = math.min(rem_dt, 0.008)
        local sp_acc = sp_k * (ui.target_vis - ui.spring_pos) - sp_c * ui.spring_vel
        ui.spring_vel = ui.spring_vel + sp_acc * step
        ui.spring_pos = ui.spring_pos + ui.spring_vel * step
        rem_dt = rem_dt - step
    end
    if math.abs(ui.target_vis - ui.spring_pos) < 0.002 and math.abs(ui.spring_vel) < 0.01 then
        ui.spring_pos = ui.target_vis
        ui.spring_vel = 0.0
    end

    -- Smooth Play <-> Pause vector morph
    local morph_tgt = state.data.paused and 1.0 or 0.0
    local prev_pm = ui.play_morph
    ui.play_morph = gfx.lerp(ui.play_morph, morph_tgt, 1.0 - math.exp(-20.0 * dt))
    if math.abs(ui.play_morph - morph_tgt) < 0.004 then ui.play_morph = morph_tgt end

    -- Info telemetry card animated reveal
    local info_tgt = (ui.hovered_id == "info" and not picker.is_open() and ui.vis > 0.2) and 1.0 or 0.0
    local prev_iv = ui.info_vis
    if info_tgt > ui.info_vis then
        ui.info_vis = math.min(info_tgt, ui.info_vis + (dt / 0.22))
    elseif info_tgt < ui.info_vis then
        ui.info_vis = math.max(info_tgt, ui.info_vis - (dt / 0.14))
    end

    -- Tactile button press squash decay
    local prev_pt = ui.press_t
    if ui.press_t > 0 then
        ui.press_t = math.max(0.0, ui.press_t - dt / 0.13)
        if ui.press_t == 0 then ui.press_id = nil end
    end

    local seek_tgt = ((ui.hovered_id == "seek" and not picker.is_open()) or ui.dragging == "seek") and 1.0 or 0.0
    local prev_sh = ui.seek_hover
    ui.seek_hover = gfx.lerp(ui.seek_hover, seek_tgt, 1.0 - math.exp(-16.0 * dt))
    if math.abs(ui.seek_hover - seek_tgt) < 0.004 then ui.seek_hover = seek_tgt end

    local vol_tgt = (ui.hovered_id == "vol_slider" or ui.dragging == "vol") and 1.0 or 0.0
    local prev_vh = ui.vol_hover
    ui.vol_hover = gfx.lerp(ui.vol_hover, vol_tgt, 1.0 - math.exp(-16.0 * dt))
    if math.abs(ui.vol_hover - vol_tgt) < 0.004 then ui.vol_hover = vol_tgt end

    local picker_active = picker.update(dt)
    local spring_active = (ui.spring_pos ~= ui.target_vis) or (ui.spring_vel ~= 0) or (prev_sp ~= ui.spring_pos)
    local animating = (ui.vis ~= ui.target_vis) or (prev_vis ~= ui.vis)
        or spring_active
        or (ui.play_morph ~= morph_tgt) or (prev_pm ~= ui.play_morph)
        or (ui.info_vis ~= info_tgt) or (prev_iv ~= ui.info_vis)
        or (ui.press_t > 0) or (prev_pt ~= ui.press_t)
        or (ui.seek_hover ~= seek_tgt) or (prev_sh ~= ui.seek_hover)
        or (ui.vol_hover ~= vol_tgt) or (prev_vh ~= ui.vol_hover)
        or picker_active

    ui.active_picker = picker.active_id()

    local dock_showing = ui.vis > 0.01 or ui.spring_pos > 0.01
    if dock_showing or picker.is_visible() then
        update_margins(ui.target_vis > 0.5)
        local sc = ui.layout.sc
        local dock_y_off = (1.0 - ui.spring_pos) * 26.0 * sc

        if ui.dirty or animating then
            if dock_showing then
                theme.draw_dock(dock_canvas, ui.layout, state.data, ui, ui.vis, dock_y_off)

                local preview_pct = (ui.dragging == "seek" and ui.drag_seek_pct) or ui.hover_seek_pct
                if preview_pct and not picker.is_open() and state.data.duration > 0 then
                    local frame = thumb.request(state.data, preview_pct * state.data.duration)
                    theme.draw_preview(preview_canvas, ui.layout, state.data, ui, frame, ui.vis, dock_y_off)
                elseif ui.info_vis > 0.01 and not picker.is_open() then
                    theme.draw_info_tooltip(preview_canvas, ui.layout, state.data, ui.info_vis, dock_y_off)
                else
                    gfx.hide_canvas(preview_canvas)
                end
            else
                gfx.hide_canvas(dock_canvas)
                gfx.hide_canvas(preview_canvas)
            end

            picker.render()
            ui.dirty = false
        end

        sync_mouse_bindings()
        if not animating then
            if anim_timer and anim_timer:is_enabled() then
                anim_timer:kill()
            end
            if ui.target_vis > 0.5 and recently_active and not (over_hud or over_picker or picker.is_open()) then
                local wait_s = math.max(0.05, CONFIG.hide_delay - (now - ui.last_activity))
                cancel_hide_timer()
                hide_timer = mp.add_timeout(wait_s, mark_dirty)
            else
                cancel_hide_timer()
            end
        else
            cancel_hide_timer()
        end
    else
        cancel_hide_timer()
        update_margins(false)
        gfx.hide_canvas(dock_canvas)
        gfx.hide_canvas(preview_canvas)
        picker.render()
        set_mouse_bindings(false)
        ui.dirty = false
        if anim_timer and anim_timer:is_enabled() then
            anim_timer:kill()
        end
    end
end

-- =========================================================================
-- Initialization & Wiring
-- =========================================================================

picker.set_on_change(wake)
thumb.set_on_ready(mark_dirty)

state.init(function(flags)
    if flags.layout then
        compute_layout()
    end
    if flags.picker then
        picker.refresh()
    end
    if flags.media then
        thumb.reset()
    end
    if ui.vis > 0.01 or picker.is_visible() then
        mark_dirty()
    else
        ui.dirty = true
    end
end)

mp.observe_property("mouse-pos", "native", function(_, v)
    if not v then return end
    local moved = (v.x ~= ui.mx or v.y ~= ui.my or v.hover ~= ui.hover)
    ui.mx = v.x or -1
    ui.my = v.y or -1
    ui.hover = v.hover or false
    if not moved then return end
    if browsing then
        if ui.hover then library.hover(ui.mx, ui.my) end
        return
    end

    if not ui.layout then
        compute_layout()
    end

    if ui.dragging then
        apply_drag(ui.mx)
        wake()
        return
    end

    update_hover()

    if ui.hover or ui.vis > 0.01 or picker.is_visible() then
        sync_mouse_bindings()
        wake()
    end
end)

mp.register_event("end-file", function()
    cancel_hide_timer()
    update_margins(false)
    thumb.reset()
    picker.close()
end)

mp.register_event("shutdown", function()
    cancel_hide_timer()
    if anim_timer then anim_timer:kill() end
    update_margins(false)
    set_mouse_bindings(false)
    thumb.reset()
    picker.destroy()
    gfx.destroy_canvas(dock_canvas)
    gfx.destroy_canvas(preview_canvas)
    gfx.cleanup()
end)

local function sync_anim_fps(fps)
    if not anim_timer then return end
    local hz = gfx.clamp(tonumber(fps) or 60, 60, 240)
    anim_timer.timeout = 1 / hz
end

compute_layout()
anim_timer = mp.add_periodic_timer(1 / 60, tick)
anim_timer:kill()

mp.observe_property("display-fps", "number", function(_, v)
    sync_anim_fps(v)
end)

progress.init(require("catalog").root)
library.init(function(active)
    browsing = active
    if active then
        anim_timer:kill()
        cancel_hide_timer()
        ui.dragging, ui.drag_seek_pct = nil, nil
        picker.close(true)
        set_mouse_bindings(false)
        gfx.hide_canvas(dock_canvas)
        gfx.hide_canvas(preview_canvas)
    else
        update_hover()
        wake()
    end
end)
