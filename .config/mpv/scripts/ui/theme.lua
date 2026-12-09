-- Swappable visual skin: "Industrial Minimal" (matte charcoal + signal orange).
-- Clean, zero-gimmick, 100% opaque pure-Cairo UI with centered dock and top-left info strip.

local gfx = require("gfx")
local state = require("state")
local cairo = gfx.cairo

local M = {}

M.style = {
    -- Font families
    font_mono = "BlexMono Nerd Font",
    font_sans = "Adwaita Sans",
    -- Centered bottom dock dimensions (at 1.0x scale)
    dock_height = 70,
    dock_radius = 4,
    dock_margin_bottom = 14,
    dock_width_ratio = 0.94,
    dock_min_width = 520,
    dock_max_width = 1120,
    -- Palette
    colors = {
        bg = { 0.075, 0.078, 0.088 },
        bg_btn = { 0.110, 0.115, 0.128 },
        bg_btn_hover = { 0.165, 0.172, 0.192 },
        border = { 0.200, 0.210, 0.235 },
        border_btn = { 0.245, 0.258, 0.290 },
        accent = { 1.000, 0.420, 0.102 },       -- Signal Orange (#FF6B1A)
        accent_hover = { 1.000, 0.510, 0.200 },
        fg = { 0.950, 0.955, 0.970 },
        fg_muted = { 0.560, 0.580, 0.625 },
        ink = { 0.065, 0.068, 0.078 },
        track = { 0.200, 0.210, 0.235 },
        cache = { 0.360, 0.375, 0.410 },
        tones = {
            blue = { bg = { 1.000, 0.420, 0.102 }, fg = { 0.065, 0.068, 0.078 } },  -- 1° Signal Orange
            amber = { bg = { 0.360, 0.720, 0.960 }, fg = { 0.065, 0.068, 0.078 } }, -- 2° Cool Cyan
            green = { bg = { 0.280, 0.780, 0.520 }, fg = { 0.065, 0.068, 0.078 } }, -- Crop / On
            red = { bg = { 0.940, 0.340, 0.340 }, fg = { 0.980, 0.980, 0.990 } },   -- Mute
            muted = { bg = { 0.850, 0.865, 0.900 }, fg = { 0.065, 0.068, 0.078 } },
        },
    },
}

local function f_mono(weight, px)
    if weight and weight ~= "" then
        return string.format("%s %s %.1fpx", M.style.font_mono, weight, px)
    end
    return string.format("%s %.1fpx", M.style.font_mono, px)
end

local function f_sans(weight, px)
    if weight and weight ~= "" then
        return string.format("%s %s %.1fpx", M.style.font_sans, weight, px)
    end
    return string.format("%s %.1fpx", M.style.font_sans, px)
end

local function tone_of(name)
    return M.style.colors.tones[name or "blue"] or M.style.colors.tones.blue
end

local function draw_panel(cr, x, y, w, h, r, vis)
    local c = M.style.colors
    gfx.rounded_rect(cr, x, y, w, h, r)
    gfx.set_color(cr, c.bg, vis)
    cairo.cairo_fill(cr)
    gfx.rounded_rect(cr, x + 0.5, y + 0.5, w - 1, h - 1, r)
    gfx.set_color(cr, c.border, vis)
    cairo.cairo_set_line_width(cr, 1.0)
    cairo.cairo_stroke(cr)
end

local function draw_box_btn(cr, x, y, w, h, r, state_mode, vis)
    local c = M.style.colors
    gfx.rounded_rect(cr, x, y, w, h, r)
    if state_mode == "open" then
        gfx.set_color(cr, c.accent, vis)
        cairo.cairo_fill(cr)
        return
    end
    gfx.set_color(cr, state_mode == "hover" and c.bg_btn_hover or c.bg_btn, vis)
    cairo.cairo_fill(cr)
    gfx.rounded_rect(cr, x + 0.5, y + 0.5, w - 1, h - 1, r)
    gfx.set_color(cr, state_mode == "active" and c.accent or c.border_btn, vis)
    cairo.cairo_set_line_width(cr, 1.0)
    cairo.cairo_stroke(cr)
end

-- =========================================================================
-- HUD Layout (Centered Bottom Dock + Top-Left Info Bar)
-- =========================================================================

function M.layout_hud(bounds, d)
    local S = M.style
    local vx, vy, vw, vh = bounds.vx, bounds.vy, bounds.vw, bounds.vh
    local sc = gfx.clamp(math.min(vw / 1280, vh / 720), 0.78, 1.35)

    local dock_w = gfx.clamp(vw * S.dock_width_ratio, S.dock_min_width * sc, S.dock_max_width * sc)
    if dock_w > vw - 24 then
        dock_w = math.max(340, vw - 24)
    end
    dock_w = math.floor(dock_w + 0.5)
    local dock_h = math.floor(S.dock_height * sc + 0.5)
    local dock_x = math.floor(vx + (vw - dock_w) * 0.5 + 0.5)
    local dock_y = math.floor(vy + vh - dock_h - S.dock_margin_bottom * sc + 0.5)

    local dock = {
        x = dock_x,
        y = dock_y,
        w = dock_w,
        h = dock_h,
        r = math.floor(S.dock_radius * sc + 0.5),
        sc = sc,
    }

    local pad_x = 14 * sc
    local seek_y = dock_y + 4 * sc
    local seek_h = 20 * sc
    local ctrl_cy = dock_y + 46 * sc
    local btn_h = math.floor(28 * sc + 0.5)
    local btn_y = ctrl_cy - btn_h * 0.5
    local play_s = math.floor(32 * sc + 0.5)

    local hb = {}
    hb.seek = { id = "seek", x = dock_x + pad_x, y = seek_y, w = dock_w - pad_x * 2, h = seek_h }

    -- Left cluster: Orange Play/Pause circle + Monospace Time + Undo/Redo
    local lx = dock_x + pad_x
    hb.play = { id = "play", x = lx, y = ctrl_cy - play_s * 0.5, w = play_s, h = play_s }
    lx = lx + play_s + 12 * sc
    local sample_time = d.duration >= 3600 and "0:00:00 / -0:00:00" or "00:00 / -00:00"
    local time_w = math.floor(gfx.measure_text(sample_time, f_mono("Medium", 11.2 * sc), nil, true) + 12 * sc + 0.5)
    hb.time = { id = "time", x = lx, y = ctrl_cy - play_s * 0.5, w = time_w, h = play_s }
    lx = lx + time_w + 8 * sc

    local sq_w = btn_h
    hb.undo = { id = "undo", x = lx, y = btn_y, w = sq_w, h = btn_h }
    lx = lx + sq_w + 4 * sc
    hb.redo = { id = "redo", x = lx, y = btn_y, w = sq_w, h = btn_h }

    -- Right cluster (right-to-left): Fullscreen, More, Speed, Sub (with icon), Audio (with icon), Vol Slider, Mute
    local rx = dock_x + dock_w - pad_x
    hb.fs = { id = "fs", x = rx - sq_w, y = btn_y, w = sq_w, h = btn_h }
    rx = rx - sq_w - 6 * sc

    hb.more = { id = "more", x = rx - sq_w, y = btn_y, w = sq_w, h = btn_h }
    rx = rx - sq_w - 6 * sc

    local f_tag = f_mono("Bold", 10.6 * sc)
    local spd_str = gfx.format_num(d.speed) .. "x"
    local spd_w = math.max(math.floor(34 * sc + 0.5), math.floor(gfx.measure_text(spd_str, f_tag) + 14 * sc + 0.5))
    hb.speed = { id = "speed", x = rx - spd_w, y = btn_y, w = spd_w, h = btn_h }
    rx = rx - spd_w - 6 * sc

    local sub_w = math.max(math.floor(54 * sc + 0.5), math.floor(gfx.measure_text(d.sub_label, f_tag) + 32 * sc + 0.5))
    hb.sub = { id = "sub", x = rx - sub_w, y = btn_y, w = sub_w, h = btn_h }
    rx = rx - sub_w - 6 * sc

    local aud_w = math.max(math.floor(50 * sc + 0.5), math.floor(gfx.measure_text(d.aud_label, f_tag) + 30 * sc + 0.5))
    hb.aud = { id = "aud", x = rx - aud_w, y = btn_y, w = aud_w, h = btn_h }
    rx = rx - aud_w - 10 * sc

    local vol_w = math.floor(66 * sc + 0.5)
    hb.vol_slider = { id = "vol_slider", x = rx - vol_w, y = btn_y, w = vol_w, h = btn_h }
    rx = rx - vol_w - 6 * sc

    hb.mute = { id = "mute", x = rx - sq_w, y = btn_y, w = sq_w, h = btn_h }

    -- Middle zone between Redo and Mute: always-hoverable [i] glyph + stacked original/parsed title
    local mid_x = hb.redo.x + hb.redo.w + 12 * sc
    local mid_right = hb.mute.x - 14 * sc
    local title_rect = nil
    if mid_right - mid_x >= sq_w then
        hb.info = { id = "info", x = mid_x, y = btn_y, w = sq_w, h = btn_h }
        local tx = mid_x + sq_w + 10 * sc
        if mid_right - tx >= 40 * sc then
            title_rect = { x = tx, y = ctrl_cy - play_s * 0.5, w = mid_right - tx, h = play_s }
        end
    end

    return { dock = dock, hitboxes = hb, title_rect = title_rect, sc = sc }
end

local function format_end_time(d)
    if d.duration <= 0 then return nil end
    local rem = math.max(0, d.duration - d.time_pos) / math.max(0.25, d.speed)
    return "Ends " .. os.date("%H:%M", math.floor(os.time() + rem))
end

-- =========================================================================
-- HUD Drawing (Dock, Info Tooltip, Thumbnail Preview)
-- =========================================================================

local function ease_out_cubic(t)
    local u = 1.0 - gfx.clamp(t, 0, 1)
    return 1.0 - u * u * u
end

local function begin_press_scale(cr, ui, id, cx, cy)
    if ui.press_id == id and (ui.press_t or 0) > 0.01 then
        local s = 1.0 - 0.10 * math.sin(ui.press_t * gfx.PI)
        cairo.cairo_save(cr)
        cairo.cairo_translate(cr, cx, cy)
        cairo.cairo_scale(cr, s, s)
        cairo.cairo_translate(cr, -cx, -cy)
        return true
    end
    return false
end

function M.draw_dock(canvas, layout, d, ui, vis, y_offset)
    local c = M.style.colors
    local dock = layout.dock
    local sc = dock.sc
    local pad = 2

    local cr = gfx.ensure_canvas(canvas, dock.w + pad * 2, dock.h + pad * 2)
    local ox, oy = dock.x - pad, dock.y + y_offset - pad
    local lx0, ly0 = pad, pad
    local br = math.floor(3 * sc + 0.5)

    local sp = ui.spring_pos or vis
    local draw_vis = gfx.clamp(vis * 1.4, 0, 1)
    local v = draw_vis

    cairo.cairo_save(cr)
    local sx = gfx.clamp(gfx.lerp(0.95, 1.0, sp), 0.88, 1.02)
    local sy = gfx.clamp(gfx.lerp(0.90, 1.0, sp), 0.85, 1.03)
    local dcx, dcy = lx0 + dock.w * 0.5, ly0 + dock.h * 0.5
    cairo.cairo_translate(cr, dcx, dcy)
    cairo.cairo_scale(cr, sx, sy)
    cairo.cairo_translate(cr, -dcx, -dcy)

    draw_panel(cr, lx0, ly0, dock.w, dock.h, dock.r, draw_vis)

    -- Segmented Signal-Orange Seekbar
    local sb = layout.hitboxes.seek
    local sbx = sb.x - ox
    local sby = (sb.y + y_offset) - oy + sb.h * 0.5
    local sbw = sb.w
    local track_h = gfx.lerp(3.2 * sc, 5.4 * sc, ui.seek_hover)

    gfx.rounded_rect(cr, sbx, sby - track_h * 0.5, sbw, track_h, track_h * 0.5)
    gfx.set_color(cr, c.track, draw_vis)
    cairo.cairo_fill(cr)

    if d.duration > 0 and d.cache_time > d.time_pos then
        local cpct = gfx.clamp(d.cache_time / d.duration, 0, 1)
        gfx.rounded_rect(cr, sbx, sby - track_h * 0.5, sbw * cpct, track_h, track_h * 0.5)
        gfx.set_color(cr, c.cache, draw_vis)
        cairo.cairo_fill(cr)
    end

    local pct = 0
    if ui.dragging == "seek" and ui.drag_seek_pct then
        pct = ui.drag_seek_pct
    elseif d.duration > 0 then
        pct = gfx.clamp(d.time_pos / d.duration, 0, 1)
    end

    if ui.hover_seek_pct and ui.seek_hover > 0.02 then
        local hp = ui.hover_seek_pct
        if hp > pct then
            gfx.rounded_rect(cr, sbx + sbw * pct, sby - track_h * 0.5, sbw * (hp - pct), track_h, track_h * 0.5)
            gfx.set_color(cr, c.accent, 0.30 * draw_vis * ui.seek_hover)
            cairo.cairo_fill(cr)
        end
        local hx = sbx + sbw * hp
        cairo.cairo_rectangle(cr, hx - 1 * sc, sby - track_h * 1.1, 2 * sc, track_h * 2.2)
        gfx.set_color(cr, c.fg, 0.85 * draw_vis * ui.seek_hover)
        cairo.cairo_fill(cr)
    end

    if pct > 0.0001 then
        local fill_w = math.min(sbw, math.max(track_h, sbw * pct))
        gfx.rounded_rect(cr, sbx, sby - track_h * 0.5, fill_w, track_h, track_h * 0.5)
        gfx.set_color(cr, c.accent, draw_vis)
        cairo.cairo_fill(cr)
    end

    -- Clean chapter segment gaps
    if d.duration > 0 and #d.chapters > 1 then
        for i = 2, #d.chapters do
            local cp = (d.chapters[i].time or 0) / d.duration
            if cp > 0.005 and cp < 0.995 then
                gfx.set_color(cr, c.bg, draw_vis)
                cairo.cairo_rectangle(cr, sbx + sbw * cp - 1.2, sby - track_h * 0.7, 2.4, track_h * 1.4)
                cairo.cairo_fill(cr)
            end
        end
    end

    -- Subtle knob on hover/drag
    if ui.seek_hover > 0.02 then
        local tx = sbx + sbw * pct
        local tr = 5.2 * sc * ui.seek_hover
        cairo.cairo_new_path(cr)
        cairo.cairo_arc(cr, tx, sby, tr, 0, 2 * gfx.PI)
        gfx.set_color(cr, c.fg, draw_vis)
        cairo.cairo_fill(cr)
    end

    if v > 0.01 then
        -- Orange circular Play / Pause button with vector morph + press squash
        local hb_play = layout.hitboxes.play
        local pcx = hb_play.x - ox + hb_play.w * 0.5
        local pcy = (hb_play.y + y_offset) - oy + hb_play.h * 0.5
        local p_sc = begin_press_scale(cr, ui, "play", pcx, pcy)
        cairo.cairo_new_path(cr)
        cairo.cairo_arc(cr, pcx, pcy, hb_play.w * 0.5, 0, 2 * gfx.PI)
        gfx.set_color(cr, ui.hovered_id == "play" and c.accent_hover or c.accent, v)
        cairo.cairo_fill(cr)
        gfx.icon_play_pause(cr, pcx, pcy, 13 * sc, ui.play_morph or (d.paused and 1.0 or 0.0), c.ink, v)
        if p_sc then cairo.cairo_restore(cr) end

        -- Monospace Time + stacked Ends HH:MM underneath
        local hb_time = layout.hitboxes.time
        local tx0, ty0 = hb_time.x - ox, (hb_time.y + y_offset) - oy
        if ui.hovered_id == "time" then
            gfx.rounded_rect(cr, tx0, ty0, hb_time.w, hb_time.h, br)
            gfx.set_color(cr, c.bg_btn, v)
            cairo.cairo_fill(cr)
        end
        local display_cur = (ui.dragging == "seek" and ui.drag_seek_pct) and (ui.drag_seek_pct * d.duration) or d.time_pos
        local t_cur = gfx.format_time(display_cur)
        local t_right = d.show_remaining
            and gfx.format_time(-math.max(0, d.duration - d.time_pos))
            or gfx.format_time(d.duration)
        local end_str = format_end_time(d)
        local f_time = f_mono("Medium", 11.2 * sc)
        local ty_main = end_str and (ty0 + 8.5 * sc) or (ty0 + hb_time.h * 0.5)
        local tw1 = gfx.draw_text(cr, t_cur, tx0 + 6 * sc, ty_main, f_time, c.fg, v, nil, "left", true)
        gfx.draw_text(cr, " / " .. t_right, tx0 + 6 * sc + tw1, ty_main, f_time, c.fg_muted, v, nil, "left", true)
        if end_str then
            gfx.draw_text(cr, end_str, tx0 + 6 * sc, ty0 + 23.0 * sc, f_mono("Medium", 9.0 * sc), c.accent, 0.92 * v, nil, "left", true)
        end

        -- Stateful Undo / Redo seek history buttons (dimmed when stack is empty)
        for _, spec in ipairs({ { layout.hitboxes.undo, -1, d.can_undo }, { layout.hitboxes.redo, 1, d.can_redo } }) do
            local hb, dir, enabled = spec[1], spec[2], spec[3]
            local ux, uy = hb.x - ox, (hb.y + y_offset) - oy
            local u_sc = begin_press_scale(cr, ui, hb.id, ux + hb.w * 0.5, uy + hb.h * 0.5)
            local mode = (enabled and ui.hovered_id == hb.id) and "hover" or "idle"
            draw_box_btn(cr, ux, uy, hb.w, hb.h, br, mode, enabled and v or (0.55 * v))
            gfx.icon_undo_redo(cr, ux + hb.w * 0.5, uy + hb.h * 0.5, 13.0 * sc, dir, enabled and c.fg or c.fg_muted, (enabled and 1.0 or 0.40) * v)
            if u_sc then cairo.cairo_restore(cr) end
        end

        -- Dedicated [i] info glyph button (hover always opens full media/telemetry card)
        local hb_info = layout.hitboxes.info
        if hb_info then
            local ix, iy = hb_info.x - ox, (hb_info.y + y_offset) - oy
            local info_hov = (ui.hovered_id == "info")
            draw_box_btn(cr, ix, iy, hb_info.w, hb_info.h, br, info_hov and "active" or "idle", v)
            gfx.icon_info(
                cr,
                ix + hb_info.w * 0.5,
                iy + hb_info.h * 0.5,
                13.5 * sc,
                info_hov and c.accent or c.fg_muted,
                v
            )
        end

        -- Stacked original filename + parsed pretty title underneath (aligned with Time / Ends)
        local tr = layout.title_rect
        if tr and tr.w >= 24 * sc then
            local tx = tr.x - ox
            local ty0_t = (tr.y + y_offset) - oy
            local title = d.title ~= "" and d.title or "mpv"
            local pretty = d.pretty_title
            local f_title = f_mono("Medium", 10.4 * sc)
            local ty_main_t = pretty and (ty0_t + 8.5 * sc) or (ty0_t + tr.h * 0.5)
            gfx.draw_text(cr, title, tx, ty_main_t, f_title, c.fg, v, tr.w, "left")
            if pretty then
                gfx.draw_text(cr, pretty, tx, ty0_t + 23.0 * sc, f_sans("Medium", 9.8 * sc), c.fg_muted, v, tr.w, "left")
            end
        end

        -- Mute box button
        local hb_mute = layout.hitboxes.mute
        local mx0, my0 = hb_mute.x - ox, (hb_mute.y + y_offset) - oy
        local m_sc = begin_press_scale(cr, ui, "mute", mx0 + hb_mute.w * 0.5, my0 + hb_mute.h * 0.5)
        draw_box_btn(cr, mx0, my0, hb_mute.w, hb_mute.h, br, ui.hovered_id == "mute" and "hover" or "idle", v)
        gfx.icon_volume(
            cr,
            mx0 + hb_mute.w * 0.5,
            my0 + hb_mute.h * 0.5,
            12.5 * sc,
            d.volume,
            d.mute,
            c.fg,
            c.tones.red.bg,
            v
        )
        if m_sc then cairo.cairo_restore(cr) end

        -- Clean white inline volume bar
        local hb_vs = layout.hitboxes.vol_slider
        local vsx = hb_vs.x - ox + 4 * sc
        local vsy = (hb_vs.y + y_offset) - oy + hb_vs.h * 0.5
        local vsw = hb_vs.w - 8 * sc
        local vth = gfx.lerp(3.0 * sc, 4.4 * sc, ui.vol_hover)
        local vpct = d.mute and 0 or gfx.clamp(d.volume / math.max(100, d.volume_max), 0, 1)

        gfx.rounded_rect(cr, vsx, vsy - vth * 0.5, vsw, vth, vth * 0.5)
        gfx.set_color(cr, c.track, v)
        cairo.cairo_fill(cr)
        if vpct > 0.005 then
            gfx.rounded_rect(cr, vsx, vsy - vth * 0.5, math.max(vth, vsw * vpct), vth, vth * 0.5)
            gfx.set_color(cr, c.fg, v)
            cairo.cairo_fill(cr)
        end
        cairo.cairo_new_path(cr)
        cairo.cairo_arc(cr, vsx + vsw * vpct, vsy, gfx.lerp(4.4 * sc, 5.8 * sc, ui.vol_hover), 0, 2 * gfx.PI)
        gfx.set_color(cr, c.fg, v)
        cairo.cairo_fill(cr)

        -- Boxed buttons: Audio, Subtitles, Speed, More, Fullscreen
        local f_tag = f_mono("Bold", 10.6 * sc)

        -- Audio (headphones icon + label)
        local hb_aud = layout.hitboxes.aud
        local ax, ay = hb_aud.x - ox, (hb_aud.y + y_offset) - oy
        local a_sc = begin_press_scale(cr, ui, "aud", ax + hb_aud.w * 0.5, ay + hb_aud.h * 0.5)
        local aud_open = (ui.active_picker == "audio")
        local aud_mode = aud_open and "open" or (ui.hovered_id == "aud" and "hover" or "idle")
        draw_box_btn(cr, ax, ay, hb_aud.w, hb_aud.h, br, aud_mode, v)
        local aud_fg = aud_open and c.ink or (d.aud_label ~= "OFF" and c.fg or c.fg_muted)
        gfx.icon_headphones(cr, ax + 13 * sc, ay + hb_aud.h * 0.5, 11.5 * sc, aud_fg, v)
        gfx.draw_text(cr, d.aud_label, ax + 23 * sc, ay + hb_aud.h * 0.5, f_tag, aud_fg, v, hb_aud.w - 26 * sc, "left")
        if a_sc then cairo.cairo_restore(cr) end

        -- Subtitles (CC icon + label)
        local hb_sub = layout.hitboxes.sub
        local sx, sy = hb_sub.x - ox, (hb_sub.y + y_offset) - oy
        local s_sc = begin_press_scale(cr, ui, "sub", sx + hb_sub.w * 0.5, sy + hb_sub.h * 0.5)
        local sub_open = (ui.active_picker == "subtitles")
        local sub_mode = sub_open and "open" or (ui.hovered_id == "sub" and "hover" or (d.sub_dual and "active" or "idle"))
        draw_box_btn(cr, sx, sy, hb_sub.w, hb_sub.h, br, sub_mode, v)
        local sub_fg = sub_open and c.ink or (d.sub_label ~= "OFF" and c.fg or c.fg_muted)
        gfx.icon_captions(cr, sx + 14 * sc, sy + hb_sub.h * 0.5, 12.0 * sc, sub_fg, v)
        gfx.draw_text(cr, d.sub_label, sx + 25 * sc, sy + hb_sub.h * 0.5, f_tag, sub_fg, v, hb_sub.w - 28 * sc, "left")
        if s_sc then cairo.cairo_restore(cr) end

        -- Speed
        local hb_spd = layout.hitboxes.speed
        local spx, spy = hb_spd.x - ox, (hb_spd.y + y_offset) - oy
        local sp_sc = begin_press_scale(cr, ui, "speed", spx + hb_spd.w * 0.5, spy + hb_spd.h * 0.5)
        local spd_open = (ui.active_picker == "speed")
        local spd_changed = math.abs(d.speed - 1.0) > 0.01
        local spd_mode = spd_open and "open" or (ui.hovered_id == "speed" and "hover" or (spd_changed and "active" or "idle"))
        draw_box_btn(cr, spx, spy, hb_spd.w, hb_spd.h, br, spd_mode, v)
        gfx.draw_text(
            cr,
            gfx.format_num(d.speed) .. "x",
            spx + hb_spd.w * 0.5,
            spy + hb_spd.h * 0.5,
            f_tag,
            spd_open and c.ink or c.fg,
            v,
            hb_spd.w - 6,
            "center"
        )
        if sp_sc then cairo.cairo_restore(cr) end

        -- More (...)
        local hb_more = layout.hitboxes.more
        local mmx, mmy = hb_more.x - ox, (hb_more.y + y_offset) - oy
        local mr_sc = begin_press_scale(cr, ui, "more", mmx + hb_more.w * 0.5, mmy + hb_more.h * 0.5)
        local more_open = (ui.active_picker == "more")
        draw_box_btn(cr, mmx, mmy, hb_more.w, hb_more.h, br, more_open and "open" or (ui.hovered_id == "more" and "hover" or "idle"), v)
        gfx.icon_more(cr, mmx + hb_more.w * 0.5, mmy + hb_more.h * 0.5, 12.5 * sc, more_open and c.ink or c.fg, v)
        if mr_sc then cairo.cairo_restore(cr) end

        -- Fullscreen
        local hb_fs = layout.hitboxes.fs
        local fx_x, fx_y = hb_fs.x - ox, (hb_fs.y + y_offset) - oy
        local f_sc = begin_press_scale(cr, ui, "fs", fx_x + hb_fs.w * 0.5, fx_y + hb_fs.h * 0.5)
        draw_box_btn(cr, fx_x, fx_y, hb_fs.w, hb_fs.h, br, ui.hovered_id == "fs" and "hover" or "idle", v)
        gfx.icon_fullscreen(cr, fx_x + hb_fs.w * 0.5, fx_y + hb_fs.h * 0.5, 12.0 * sc, d.fullscreen, c.fg, v)
        if f_sc then cairo.cairo_restore(cr) end
    end

    cairo.cairo_restore(cr)
    gfx.commit_canvas(canvas, ox, oy)
end

function M.draw_info_tooltip(canvas, layout, d, vis, dock_y_offset)
    local hb = layout.hitboxes.info
    if not hb or vis <= 0.05 then
        gfx.hide_canvas(canvas)
        return
    end

    local c = M.style.colors
    local sc = layout.sc
    local info = state.media_info()

    local f_title = f_mono("Bold", 11.2 * sc)
    local f_pretty = f_sans("Medium", 10.6 * sc)
    local f_badge = f_mono("Medium", 9.4 * sc)
    local f_key = f_mono("Bold", 9.0 * sc)
    local f_val = f_mono("Medium", 10.0 * sc)

    local pad_l = 15 * sc
    local pad_r = 14 * sc
    local key_col_w = 64 * sc
    local row_h = 19 * sc
    local max_card_w = math.max(300 * sc, d.osd_w - 28 * sc)

    local raw_tw, title_h = gfx.measure_text(info.title, f_title)
    local pretty_w, pretty_h = 0, 0
    if info.pretty_title then
        pretty_w, pretty_h = gfx.measure_text(info.pretty_title, f_pretty)
    end
    local badge_w = info.badge ~= "" and (gfx.measure_text(info.badge, f_badge) + 12 * sc) or 0
    local end_w = info.ends and gfx.measure_text(info.ends, f_badge, nil, true) or 0
    local rem_str = d.duration > 0 and ("· " .. gfx.format_time(math.max(0, d.duration - d.time_pos) / math.max(0.25, d.speed)) .. " left") or nil
    local rem_w = rem_str and gfx.measure_text(rem_str, f_badge, nil, true) or 0

    local sub_w = (badge_w > 0 and (badge_w + 10 * sc) or 0)
        + (end_w > 0 and (end_w + 10 * sc) or 0)
        + rem_w
    local has_sub = (info.badge ~= "" or info.ends ~= nil)

    local content_w = math.max(raw_tw, pretty_w, sub_w)
    for _, r in ipairs(info.rows) do
        local vw = gfx.measure_text(r.value, f_val, nil, true)
        content_w = math.max(content_w, key_col_w + vw)
    end

    local pretty_gap = info.pretty_title and (pretty_h + 4 * sc) or 0
    local header_h = math.floor((title_h + pretty_gap + (has_sub and (36 * sc) or (18 * sc))) + 0.5)
    local rows_h = #info.rows > 0 and (#info.rows * row_h + 14 * sc) or 0
    local card_w = math.floor(math.min(max_card_w, content_w + pad_l + pad_r + 4 * sc) + 0.5)
    local card_h = math.floor(header_h + rows_h + 0.5)
    local pad = 2

    local cr = gfx.ensure_canvas(canvas, card_w + pad * 2, card_h + pad * 2)
    local e = ease_out_cubic(vis)
    local slide = (1.0 - e) * 10.0 * sc
    local draw_a = gfx.clamp(vis * 1.4, 0, 1)

    cairo.cairo_save(cr)
    if e < 0.995 then
        local ps = gfx.lerp(0.96, 1.0, e)
        local cx, cy = pad + card_w * 0.5, pad + card_h
        cairo.cairo_translate(cr, cx, cy)
        cairo.cairo_scale(cr, ps, ps)
        cairo.cairo_translate(cr, -cx, -cy)
    end

    draw_panel(cr, pad, pad, card_w, card_h, math.floor(4 * sc + 0.5), draw_a)

    -- Signature 3px Signal-Orange left stripe
    cairo.cairo_rectangle(cr, pad, pad, 3 * sc, card_h)
    gfx.set_color(cr, c.accent, draw_a)
    cairo.cairo_fill(cr)

    -- Row 1: Full untruncated original filename + parsed pretty title underneath
    local max_tw = card_w - pad_l - pad_r
    local title_y = pad + 11 * sc + title_h * 0.5
    gfx.draw_text(cr, info.title, pad + pad_l, title_y, f_title, c.fg, draw_a, max_tw, "left")

    if info.pretty_title then
        local py = pad + 11 * sc + title_h + 4 * sc + pretty_h * 0.5
        gfx.draw_text(cr, info.pretty_title, pad + pad_l, py, f_pretty, c.fg_muted, draw_a, max_tw, "left")
    end

    -- Row 2: Resolution badge + Ends HH:MM + Remaining
    if has_sub then
        local cx = pad + pad_l
        local cy = pad + header_h - 13 * sc
        if info.badge ~= "" then
            local bh = 16 * sc
            gfx.rounded_rect(cr, cx, cy - bh * 0.5, badge_w, bh, 2.5 * sc)
            gfx.set_color(cr, c.bg_btn, draw_a)
            cairo.cairo_fill(cr)
            gfx.rounded_rect(cr, cx + 0.5, cy - bh * 0.5 + 0.5, badge_w - 1, bh - 1, 2.5 * sc)
            gfx.set_color(cr, c.border_btn, draw_a)
            cairo.cairo_set_line_width(cr, 1.0)
            cairo.cairo_stroke(cr)
            gfx.draw_text(cr, info.badge, cx + badge_w * 0.5, cy, f_badge, c.fg, draw_a, nil, "center")
            cx = cx + badge_w + 10 * sc
        end
        if info.ends then
            gfx.draw_text(cr, info.ends, cx, cy, f_badge, c.accent, draw_a, nil, "left", true)
            cx = cx + end_w + 10 * sc
        end
        if rem_str then
            gfx.draw_text(cr, rem_str, cx, cy, f_badge, c.fg_muted, draw_a, nil, "left", true)
        end
    end

    -- Hairline divider + staggered monospace telemetry rows
    if #info.rows > 0 then
        local div_y = pad + header_h + 0.5
        cairo.cairo_new_path(cr)
        cairo.cairo_move_to(cr, pad + 3 * sc, div_y)
        cairo.cairo_line_to(cr, pad + card_w - 1, div_y)
        gfx.set_color(cr, c.border, draw_a)
        cairo.cairo_set_line_width(cr, 1.0)
        cairo.cairo_stroke(cr)

        local val_max_w = card_w - pad_l - pad_r - key_col_w
        local ry = pad + header_h + 7 * sc + row_h * 0.5
        for _, r in ipairs(info.rows) do
            gfx.draw_text(cr, r.label, pad + pad_l, ry, f_key, c.fg_muted, draw_a, nil, "left")
            local vcol = r.tone == "warn" and c.tones.amber.fg or c.fg
            gfx.draw_text(cr, r.value, pad + pad_l + key_col_w, ry, f_val, vcol, draw_a, val_max_w, "left", true)
            ry = ry + row_h
        end
    end

    cairo.cairo_restore(cr)

    -- Anchor cleanly above the [i] glyph (left-aligned with it, clamped inside window)
    local tx = gfx.clamp(hb.x - pad, 10, d.osd_w - card_w - pad * 2 - 10)
    local ty = layout.dock.y + dock_y_offset - card_h - 8 * sc - pad + slide
    gfx.commit_canvas(canvas, tx, ty)
end

function M.draw_preview(canvas, layout, d, ui, thumb_frame, vis, dock_y_offset)
    local pct = (ui.dragging == "seek" and ui.drag_seek_pct) or ui.hover_seek_pct
    if not pct or d.duration <= 0 or vis <= 0.05 then
        gfx.hide_canvas(canvas)
        return
    end

    local c = M.style.colors
    local sc = layout.sc
    local sec = pct * d.duration
    local t_str = gfx.format_time(sec)
    local ch_title = state.chapter_at(sec)

    local f_t = f_mono("Bold", 10.6 * sc)
    local f_c = f_sans("", 10.6 * sc)
    local pad = 2
    local sb = layout.hitboxes.seek
    local anchor_cx = sb.x + sb.w * pct

    if thumb_frame and thumb_frame.buf then
        local img_w = math.floor(thumb_frame.w * sc + 0.5)
        local img_h = math.floor(thumb_frame.h * sc + 0.5)
        local fpad = math.floor(4 * sc + 0.5)
        local footer_h = math.floor(24 * sc + 0.5)
        local card_w = img_w + fpad * 2
        local card_h = img_h + fpad + footer_h
        local r = math.floor(4 * sc + 0.5)

        local cr = gfx.ensure_canvas(canvas, card_w + pad * 2, card_h + pad * 2)
        draw_panel(cr, pad, pad, card_w, card_h, r, vis)
        gfx.draw_bgra_image(cr, thumb_frame.buf, thumb_frame.w, thumb_frame.h, pad + fpad, pad + fpad, img_w, img_h, 2 * sc, vis)

        local fy = pad + fpad + img_h + footer_h * 0.5
        if ch_title and ch_title ~= "" then
            local tw = gfx.draw_text(cr, t_str, pad + fpad + 3 * sc, fy, f_t, c.accent, vis, nil, "left", true)
            local max_cw = img_w - tw - 12 * sc
            if max_cw > 28 then
                gfx.draw_text(cr, "· " .. ch_title, pad + fpad + 3 * sc + tw + 6 * sc, fy, f_c, c.fg_muted, vis, max_cw, "left")
            end
        else
            gfx.draw_text(cr, t_str, pad + card_w * 0.5, fy, f_t, c.accent, vis, nil, "center", true)
        end

        local tx = gfx.clamp(anchor_cx - card_w * 0.5 - pad, 10, d.osd_w - card_w - pad * 2 - 10)
        local ty = layout.dock.y + dock_y_offset - card_h - 8 * sc - pad
        gfx.commit_canvas(canvas, tx, ty)
    else
        local label = (ch_title and ch_title ~= "") and (t_str .. "  ·  " .. ch_title) or t_str
        local tw, th = gfx.measure_text(label, f_t, 240 * sc, true)
        local bw = math.floor(tw + 18 * sc + 0.5)
        local bh = math.floor(th + 10 * sc + 0.5)

        local cr = gfx.ensure_canvas(canvas, bw + pad * 2, bh + pad * 2)
        draw_panel(cr, pad, pad, bw, bh, 3 * sc, vis)
        gfx.draw_text(cr, label, pad + bw * 0.5, pad + bh * 0.5, f_t, c.accent, vis, 240 * sc, "center", true)

        local tx = gfx.clamp(anchor_cx - bw * 0.5 - pad, 10, d.osd_w - bw - pad * 2 - 10)
        local ty = layout.dock.y + dock_y_offset - bh - 8 * sc - pad
        gfx.commit_canvas(canvas, tx, ty)
    end
end

-- =========================================================================
-- Matching Industrial Minimal Popups (Layout + Drawing for picker.lua)
-- =========================================================================

local function picker_row_height(item, sc)
    if item.slider then
        return math.floor(46 * sc + 0.5)
    end
    if item.meta and item.meta ~= "" then
        return math.floor(42 * sc + 0.5)
    end
    return math.floor(33 * sc + 0.5)
end

function M.picker_row_offset(items, idx, sc)
    local gap = math.floor(3 * sc + 0.5)
    local y = 0
    for i = 1, idx - 1 do
        y = y + picker_row_height(items[i], sc) + gap
    end
    return y, picker_row_height(items[idx], sc)
end

function M.layout_picker(bounds, anchor, data)
    local sc = bounds.sc or 1.0
    local items = data.items or {}
    local f_rows = data.footer_rows or {}

    local pad = math.floor(10 * sc + 0.5)
    local header_h = math.floor(34 * sc + 0.5)
    local footer_row_h = math.floor(29 * sc + 0.5)
    local footer_h = (#f_rows > 0) and (math.floor(10 * sc) + #f_rows * footer_row_h) or 0

    local pref_w = math.floor((data.width or 330) * sc + 0.5)
    local max_w = math.max(240, bounds.vw - 32)
    local w = math.floor(gfx.clamp(pref_w, math.min(240 * sc, max_w), max_w) + 0.5)

    local content_h = 0
    if #items == 0 then
        content_h = math.floor(40 * sc + 0.5)
    else
        local gap = math.floor(3 * sc + 0.5)
        for i, item in ipairs(items) do
            content_h = content_h + picker_row_height(item, sc)
            if i < #items then content_h = content_h + gap end
        end
    end

    local anchor_top = (anchor and anchor.y) or (bounds.vy + bounds.vh - 90 * sc)
    local avail_above = (anchor_top - 12 * sc) - (bounds.vy + 14 * sc)
    local max_list_h = math.max(
        math.floor(96 * sc),
        math.min(math.floor(375 * sc), avail_above - header_h - footer_h - pad * 2)
    )

    local list_h = math.min(content_h, max_list_h)
    local total_h = math.floor(header_h + pad * 0.5 + list_h + (footer_h > 0 and footer_h or pad * 0.7) + 0.5)

    local anchor_cx = anchor and (anchor.x + anchor.w * 0.5) or (bounds.vx + bounds.vw * 0.5)
    local x = math.floor(gfx.clamp(anchor_cx - w * 0.5, bounds.vx + 14 * sc, bounds.vx + bounds.vw - w - 14 * sc) + 0.5)
    local y = math.floor(gfx.clamp(anchor_top - total_h - 8 * sc, bounds.vy + 12 * sc, bounds.vy + bounds.vh - total_h - 12 * sc) + 0.5)

    return {
        rect = { x = x, y = y, w = w, h = total_h, r = math.floor(4 * sc + 0.5), sc = sc },
        list_rect = {
            x = x + pad * 0.7,
            y = y + header_h + math.floor(4 * sc),
            w = w - pad * 1.4,
            h = list_h,
        },
        max_scroll = math.max(0, content_h - list_h),
    }
end

function M.draw_picker(canvas, pst, vis)
    local c = M.style.colors
    local r = pst.rect
    local sc = r.sc or 1.0
    local pe = ease_out_cubic(vis)
    local slide = (1.0 - pe) * 10.0 * sc
    local pad = 2

    local ox = r.x - pad
    local oy = r.y + slide - pad
    local lx0, ly0 = pad, pad
    local br = math.floor(3 * sc + 0.5)

    local cr = gfx.ensure_canvas(canvas, r.w + pad * 2, r.h + pad * 2)
    local draw_a = gfx.clamp(vis * 1.4, 0, 1)
    cairo.cairo_save(cr)
    if pe < 0.995 then
        local ps = gfx.lerp(0.96, 1.0, pe)
        local cx, cy = lx0 + r.w * 0.5, ly0 + r.h
        cairo.cairo_translate(cr, cx, cy)
        cairo.cairo_scale(cr, ps, ps)
        cairo.cairo_translate(cr, -cx, -cy)
    end
    draw_panel(cr, lx0, ly0, r.w, r.h, r.r, draw_a)

    local data = pst.data
    local header_h = math.floor(34 * sc + 0.5)
    local f_title = f_mono("Bold", 11.4 * sc)
    local f_hint = f_mono("", 9.4 * sc)
    local f_label = f_sans("Medium", 11.8 * sc)
    local f_meta = f_mono("", 9.4 * sc)
    local f_pill = f_mono("Bold", 9.8 * sc)

    -- Header with crisp 3px orange left bar
    cairo.cairo_rectangle(cr, lx0, ly0, 3 * sc, header_h)
    gfx.set_color(cr, c.accent, vis)
    cairo.cairo_fill(cr)

    local h_cy = ly0 + header_h * 0.5
    gfx.draw_text(cr, (data.title or "SELECT"):upper(), lx0 + 13 * sc, h_cy, f_title, c.fg, vis)
    if data.hint and data.hint ~= "" then
        gfx.draw_text(cr, data.hint, lx0 + r.w - 12 * sc, h_cy, f_hint, c.fg_muted, vis, r.w * 0.55, "right")
    end

    gfx.set_color(cr, c.border, vis)
    cairo.cairo_rectangle(cr, lx0, ly0 + header_h, r.w, 1)
    cairo.cairo_fill(cr)

    -- Scrollable list
    pst.row_rects = {}
    pst.action_rects = {}
    pst.slider_rects = {}

    local lr = pst.list_rect
    local lr_lx = lr.x - ox
    local lr_ly = (lr.y + slide) - oy
    local has_scroll = pst.max_scroll > 0.5
    local sb_reserve = has_scroll and math.floor(8 * sc) or 0
    local row_w = lr.w - sb_reserve

    cairo.cairo_save(cr)
    cairo.cairo_rectangle(cr, lr_lx, lr_ly, lr.w, lr.h)
    cairo.cairo_clip(cr)

    local items = data.items or {}
    if #items == 0 then
        gfx.draw_text(cr, data.empty_text or "No items", lr_lx + lr.w * 0.5, lr_ly + lr.h * 0.5, f_meta, c.fg_muted, vis, nil, "center")
    else
        local gap = math.floor(3 * sc + 0.5)
        local cur_y = lr_ly - pst.scroll
        local win_y = lr.y - pst.scroll

        for i, item in ipairs(items) do
            local rh = picker_row_height(item, sc)
            if cur_y + rh >= lr_ly - 4 and cur_y <= lr_ly + lr.h + 4 then
                local is_hov = (pst.hovered_row == i)
                local is_foc = (pst.focused_row == i)
                local is_sel = item.selected

                pst.row_rects[#pst.row_rects + 1] = { row = i, x = lr.x, y = win_y, w = row_w, h = rh }

                if is_hov or is_foc or is_sel then
                    gfx.rounded_rect(cr, lr_lx, cur_y, row_w, rh, br)
                    if is_hov then
                        gfx.set_color(cr, c.bg_btn_hover, vis)
                    elseif is_sel then
                        gfx.set_color(cr, tone_of(item.accent).bg, 0.13 * vis)
                    else
                        gfx.set_color(cr, c.bg_btn, vis)
                    end
                    cairo.cairo_fill(cr)
                end

                if is_sel or item.accent then
                    cairo.cairo_rectangle(cr, lr_lx, cur_y + 4 * sc, 2.5 * sc, rh - 8 * sc)
                    gfx.set_color(cr, tone_of(item.accent).bg, vis)
                    cairo.cairo_fill(cr)
                end

                local right_x = lr_lx + row_w - 8 * sc
                local win_right_x = lr.x + row_w - 8 * sc

                if item.slider then
                    local s = item.slider
                    local pad_x = 11 * sc
                    local track_x = lr_lx + pad_x
                    local track_w = row_w - pad_x * 2
                    local track_y = cur_y + rh - 12.5 * sc
                    local is_drag = pst.drag_slider and pst.drag_slider.row == i
                    local def = s.default or 0
                    local val = s.value or def
                    local modified = math.abs(val - def) >= 0.005

                    pst.slider_rects[#pst.slider_rects + 1] = {
                        row = i,
                        x = lr.x + pad_x,
                        y = win_y,
                        w = track_w,
                        h = rh,
                    }

                    local top_y = cur_y + 14.5 * sc
                    local val_str = s.format and s.format(val) or tostring(val)
                    gfx.draw_text(cr, item.label, track_x, top_y, f_label, c.fg, vis, track_w - 52 * sc, "left")
                    gfx.draw_text(cr, val_str, track_x + track_w, top_y, f_meta, modified and c.accent or c.fg_muted, vis, nil, "right", true)

                    local span = math.max(1e-6, s.max - s.min)
                    local def_pct = gfx.clamp((def - s.min) / span, 0, 1)
                    local val_pct = gfx.clamp((val - s.min) / span, 0, 1)
                    local cx = track_x + track_w * def_pct
                    local kx = track_x + track_w * val_pct
                    local th = (is_hov or is_drag) and (4.2 * sc) or (3.0 * sc)

                    gfx.rounded_rect(cr, track_x, track_y - th * 0.5, track_w, th, th * 0.5)
                    gfx.set_color(cr, c.track, vis)
                    cairo.cairo_fill(cr)

                    -- Center 0-point reference notch
                    cairo.cairo_rectangle(cr, cx - 0.7 * sc, track_y - 4.5 * sc, 1.4 * sc, 9.0 * sc)
                    gfx.set_color(cr, c.fg_muted, 0.65 * vis)
                    cairo.cairo_fill(cr)

                    -- Bipolar orange fill expanding left or right from center 0
                    local fw = math.abs(kx - cx)
                    if fw > 0.5 then
                        gfx.rounded_rect(cr, math.min(cx, kx), track_y - th * 0.5, fw, th, th * 0.5)
                        gfx.set_color(cr, c.accent, vis)
                        cairo.cairo_fill(cr)
                    end

                    -- Crisp white circular knob
                    local kr = (is_hov or is_drag) and (5.6 * sc) or (4.5 * sc)
                    cairo.cairo_new_path(cr)
                    cairo.cairo_arc(cr, kx, track_y, kr, 0, 2 * gfx.PI)
                    gfx.set_color(cr, c.fg, vis)
                    cairo.cairo_fill(cr)
                elseif item.actions and #item.actions > 0 then
                    local pill_h = math.floor(20 * sc + 0.5)
                    local pill_gap = math.floor(4 * sc + 0.5)
                    for a_idx = #item.actions, 1, -1 do
                        local act = item.actions[a_idx]
                        local tw = gfx.measure_text(act.label, f_pill)
                        local pw = math.max(math.floor(24 * sc), math.floor(tw + 12 * sc + 0.5))
                        local px = right_x - pw
                        local py = cur_y + (rh - pill_h) * 0.5
                        local wpx = win_right_x - pw
                        local wpy = win_y + (rh - pill_h) * 0.5

                        pst.action_rects[#pst.action_rects + 1] = {
                            row = i,
                            action_id = act.id,
                            x = wpx,
                            y = wpy,
                            w = pw,
                            h = pill_h,
                        }

                        local ahov = pst.hovered_action
                            and pst.hovered_action.row == i
                            and pst.hovered_action.action_id == act.id
                        local tone = tone_of(act.tone)

                        gfx.rounded_rect(cr, px, py, pw, pill_h, 2.5 * sc)
                        if act.active then
                            gfx.set_color(cr, tone.bg, vis)
                            cairo.cairo_fill(cr)
                            gfx.draw_text(cr, act.label, px + pw * 0.5, py + pill_h * 0.5, f_pill, tone.fg, vis, nil, "center")
                        else
                            gfx.set_color(cr, ahov and c.bg_btn_hover or c.bg_btn, vis)
                            cairo.cairo_fill(cr)
                            gfx.rounded_rect(cr, px + 0.5, py + 0.5, pw - 1, pill_h - 1, 2.5 * sc)
                            gfx.set_color(cr, ahov and c.fg_muted or c.border_btn, vis)
                            cairo.cairo_set_line_width(cr, 1.0)
                            cairo.cairo_stroke(cr)
                            gfx.draw_text(cr, act.label, px + pw * 0.5, py + pill_h * 0.5, f_pill, ahov and c.fg or c.fg_muted, vis, nil, "center")
                        end

                        right_x = px - pill_gap
                        win_right_x = wpx - pill_gap
                    end
                else
                    if item.chevron then
                        gfx.icon_chevron(cr, right_x - 5 * sc, cur_y + rh * 0.5, 10.5 * sc, 1, c.fg_muted, vis)
                        right_x = right_x - 15 * sc
                    end
                    if item.right_text and item.right_text ~= "" then
                        local rc = is_sel and tone_of(item.accent).bg or c.fg_muted
                        local rtw = gfx.draw_text(cr, item.right_text, right_x, cur_y + rh * 0.5, f_meta, rc, vis, nil, "right", true)
                        right_x = right_x - rtw - 8 * sc
                    elseif is_sel and not item.chevron then
                        gfx.icon_check(cr, right_x - 7 * sc, cur_y + rh * 0.5, 12.5 * sc, tone_of(item.accent).bg, vis)
                        right_x = right_x - 19 * sc
                    end
                end

                if not item.slider then
                    local text_x = lr_lx + 11 * sc
                    local max_tw = math.max(40, right_x - text_x - 6 * sc)
                    if item.meta and item.meta ~= "" then
                        gfx.draw_text(cr, item.label, text_x, cur_y + rh * 0.34, f_label, c.fg, vis, max_tw, "left")
                        gfx.draw_text(cr, item.meta, text_x, cur_y + rh * 0.70, f_meta, c.fg_muted, vis, max_tw, "left")
                    else
                        gfx.draw_text(cr, item.label, text_x, cur_y + rh * 0.50, f_label, c.fg, vis, max_tw, "left")
                    end
                end
            end

            cur_y = cur_y + rh + gap
            win_y = win_y + rh + gap
        end
    end

    if has_scroll then
        local sb_w = 3.0 * sc
        local sb_x = lr_lx + lr.w - sb_w
        local total_h = lr.h + pst.max_scroll
        local thumb_h = math.max(22 * sc, lr.h * (lr.h / total_h))
        local thumb_y = lr_ly + (lr.h - thumb_h) * (pst.scroll / pst.max_scroll)
        cairo.cairo_rectangle(cr, sb_x, lr_ly, sb_w, lr.h)
        gfx.set_color(cr, c.track, vis)
        cairo.cairo_fill(cr)
        cairo.cairo_rectangle(cr, sb_x, thumb_y, sb_w, thumb_h)
        gfx.set_color(cr, c.accent, vis)
        cairo.cairo_fill(cr)
    end

    cairo.cairo_restore(cr)

    -- Footer quick-action rows
    pst.footer_rects = {}
    local f_rows = data.footer_rows or {}
    if #f_rows > 0 then
        local row_h = math.floor(29 * sc + 0.5)
        local f_top = ly0 + r.h - (#f_rows * row_h + math.floor(8 * sc))

        gfx.set_color(cr, c.border, vis)
        cairo.cairo_rectangle(cr, lx0, f_top, r.w, 1)
        cairo.cairo_fill(cr)

        local f_pad = 10 * sc
        local f_gap = 5 * sc
        local btn_h = math.floor(22 * sc + 0.5)

        for r_idx, row in ipairs(f_rows) do
            local total_w_units = 0
            local extra_gaps = 0
            for _, f in ipairs(row) do
                total_w_units = total_w_units + (f.weight or 1.0)
                if f.gap_after then extra_gaps = extra_gaps + f.gap_after * sc end
            end
            local avail_w = r.w - f_pad * 2 - f_gap * (#row - 1) - extra_gaps
            local btn_y = f_top + math.floor(5 * sc) + (r_idx - 1) * row_h + math.floor((row_h - btn_h) * 0.5)
            local win_btn_y = r.y + (btn_y - ly0)
            local bx = lx0 + f_pad

            for b_idx, f in ipairs(row) do
                local bw = avail_w * ((f.weight or 1.0) / total_w_units)
                local wbx = r.x + (bx - lx0)
                local key = r_idx .. ":" .. b_idx
                pst.footer_rects[#pst.footer_rects + 1] = {
                    key = key,
                    btn = f,
                    x = wbx,
                    y = win_btn_y,
                    w = bw,
                    h = btn_h,
                }

                local fhov = (pst.hovered_footer == key) and not f.disabled
                local tone = tone_of(f.tone)
                gfx.rounded_rect(cr, bx, btn_y, bw, btn_h, 2.5 * sc)
                if f.active then
                    gfx.set_color(cr, tone.bg, vis)
                    cairo.cairo_fill(cr)
                    gfx.draw_text(cr, f.label, bx + bw * 0.5, btn_y + btn_h * 0.5, f_pill, tone.fg, vis, bw - 6, "center")
                else
                    gfx.set_color(cr, fhov and c.bg_btn_hover or c.bg_btn, vis)
                    cairo.cairo_fill(cr)
                    gfx.rounded_rect(cr, bx + 0.5, btn_y + 0.5, bw - 1, btn_h - 1, 2.5 * sc)
                    gfx.set_color(cr, fhov and c.fg_muted or c.border_btn, vis)
                    cairo.cairo_set_line_width(cr, 1.0)
                    cairo.cairo_stroke(cr)
                    gfx.draw_text(cr, f.label, bx + bw * 0.5, btn_y + btn_h * 0.5, f_pill, c.fg, (f.disabled and 0.28 or (fhov and 1.0 or 0.85)) * vis, bw - 6, "center")
                end
                bx = bx + bw + f_gap + (f.gap_after and f.gap_after * sc or 0)
            end
        end
    end

    cairo.cairo_restore(cr)
    gfx.commit_canvas(canvas, ox, oy)
end

return M
