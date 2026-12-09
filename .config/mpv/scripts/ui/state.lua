-- Reactive mpv state store and clean playback/track/tool actions.

local mp = require("mp")
local gfx = require("gfx")

local M = {}

local d = {
    osd_w = 1280,
    osd_h = 720,
    ml = 0,
    mr = 0,
    mt = 0,
    mb = 0,

    paused = false,
    time_pos = 0,
    duration = 0,
    cache_time = 0,
    show_remaining = false,

    volume = 80,
    volume_max = 130,
    mute = false,
    speed = 1.0,
    fullscreen = false,

    path = "",
    title = "",
    video_w = 0,
    video_h = 0,
    video_dw = 0,
    video_dh = 0,
    video_codec = "",
    fps = 0,
    is_hdr = false,
    is_image = false,

    tracks = {},
    chapters = {},
    chapter_idx = -1,

    aid = nil,
    audio_delay = 0,
    aud_label = "OFF",
    aud_info = "",

    sid = nil,
    secondary_sid = nil,
    secondary_sub_pos = 0,
    secondary_sub_ass_override = "strip",
    sub_scale = 1.0,
    sub_delay = 0,
    sub_label = "OFF",
    sub_dual = false,

    video_crop = "",
    autoskip = true,
    can_undo = false,
    can_redo = false,
}

M.data = d

function M.lang_code(lang)
    if not lang or lang == "" then
        return nil
    end
    -- Strip BCP-47 region/script suffix (e.g. en-US -> EN, ja-JP -> JA, eng -> ENG)
    local base = lang:match("^([^%-_]+)") or lang
    return base:upper():sub(1, 3)
end

function M.video_rect()
    local vx, vy = d.ml, d.mt
    local vw = d.osd_w - d.ml - d.mr
    local vh = d.osd_h - d.mt - d.mb
    if vw < 320 or vh < 200 then
        return 0, 0, d.osd_w, d.osd_h
    end
    return vx, vy, vw, vh
end

function M.chapter_at(sec)
    if not d.chapters or #d.chapters == 0 then
        return nil
    end
    local found = nil
    for _, ch in ipairs(d.chapters) do
        if (ch.time or 0) <= sec then
            found = ch.title
        else
            break
        end
    end
    return found
end

function M.resolution_badge()
    local badge = ""
    if d.video_w >= 3800 or d.video_h >= 2100 then
        badge = "4K"
    elseif d.video_w >= 2500 or d.video_h >= 1400 then
        badge = "1440P"
    elseif d.video_w >= 1900 or d.video_h >= 1000 then
        badge = "1080P"
    elseif d.video_w >= 1260 or d.video_h >= 700 then
        badge = "720P"
    end
    if d.is_hdr then
        badge = badge ~= "" and (badge .. " HDR") or "HDR"
    end
    return badge
end

local function refresh_track_badges()
    local p_sub, s_sub, cur_aud = nil, nil, nil
    local sid = tonumber(d.sid)
    local ssid = tonumber(d.secondary_sid)
    local aid = tonumber(d.aid)

    for _, t in ipairs(d.tracks) do
        if t.type == "sub" then
            if sid and t.id == sid then p_sub = t end
            if ssid and t.id == ssid then s_sub = t end
        elseif t.type == "audio" then
            if aid and t.id == aid then cur_aud = t end
        end
    end

    local function sub_short(t)
        return M.lang_code(t.lang) or ("S" .. tostring(t.id))
    end

    if p_sub and s_sub then
        d.sub_label = sub_short(p_sub) .. "+" .. sub_short(s_sub)
        d.sub_dual = true
    elseif p_sub then
        d.sub_label = sub_short(p_sub)
        d.sub_dual = false
    elseif s_sub then
        d.sub_label = "2:" .. sub_short(s_sub)
        d.sub_dual = true
    else
        d.sub_label = "OFF"
        d.sub_dual = false
    end

    if cur_aud then
        d.aud_label = M.lang_code(cur_aud.lang) or ("A" .. tostring(cur_aud.id))
        local parts = {}
        if cur_aud.codec and cur_aud.codec ~= "" then
            parts[#parts + 1] = cur_aud.codec:upper()
        end
        local ch = cur_aud["demux-channel-count"]
        if ch then
            local ch_map = { [2] = "2.0", [6] = "5.1", [8] = "7.1" }
            parts[#parts + 1] = ch_map[ch] or (tostring(ch) .. "ch")
        end
        d.aud_info = table.concat(parts, " ")
    else
        d.aud_label = "OFF"
        d.aud_info = ""
    end
end

-- =========================================================================
-- Actions
-- =========================================================================

function M.toggle_pause()
    mp.commandv("cycle", "pause")
end

function M.seek_pct(pct, exact)
    if d.duration <= 0 then return end
    local target = gfx.clamp(pct, 0, 1) * d.duration
    mp.commandv("seek", target, "absolute", exact and "exact" or "keyframes")
end

function M.set_volume(vol)
    local v = math.floor(gfx.clamp(vol, 0, math.max(100, d.volume_max)) + 0.5)
    mp.set_property_number("volume", v)
    if d.mute and v > 0 then
        mp.set_property_bool("mute", false)
    end
end

function M.step_volume(delta)
    M.set_volume(d.volume + delta)
end

function M.toggle_mute()
    mp.commandv("cycle", "mute")
end

function M.toggle_fullscreen()
    mp.commandv("cycle", "fullscreen")
end

function M.toggle_remaining()
    d.show_remaining = not d.show_remaining
end

function M.set_primary_sub(id)
    local cur_p = tonumber(d.sid)
    local cur_s = tonumber(d.secondary_sid)
    if cur_p == id then
        mp.set_property("sid", "no")
    else
        if cur_s == id then
            mp.set_property("secondary-sid", "no")
        end
        mp.set_property_number("sid", id)
    end
end

function M.set_secondary_sub(id)
    local cur_p = tonumber(d.sid)
    local cur_s = tonumber(d.secondary_sid)
    if cur_s == id then
        mp.set_property("secondary-sid", "no")
    else
        if cur_p == id then
            mp.set_property("sid", "no")
        end
        mp.set_property_number("secondary-sid", id)
    end
end

function M.swap_subs()
    local p = tonumber(d.sid)
    local s = tonumber(d.secondary_sid)
    mp.set_property("sid", "no")
    mp.set_property("secondary-sid", "no")
    if s then mp.set_property_number("sid", s) end
    if p then mp.set_property_number("secondary-sid", p) end
end

function M.disable_subs()
    mp.set_property("sid", "no")
    mp.set_property("secondary-sid", "no")
end

function M.step_sub_scale(delta)
    local next_scale = gfx.clamp(math.floor((d.sub_scale + delta) * 20 + 0.5) / 20, 0.25, 3.0)
    mp.set_property_number("sub-scale", next_scale)
end

function M.reset_sub_scale()
    mp.set_property_number("sub-scale", 1.0)
end

function M.step_sub_delay(delta)
    local next_delay = math.floor((d.sub_delay + delta) * 10 + 0.5) / 10
    mp.set_property_number("sub-delay", next_delay)
end

function M.reset_sub_delay()
    mp.set_property_number("sub-delay", 0)
end

function M.toggle_sec_pos()
    local at_bottom = (tonumber(d.secondary_sub_pos) or 0) >= 50
    mp.set_property_number("secondary-sub-pos", at_bottom and 0 or 100)
end

function M.toggle_sec_ass()
    local keep_ass = d.secondary_sub_ass_override == "no"
    mp.set_property("secondary-sub-ass-override", keep_ass and "strip" or "no")
end

function M.set_audio(id)
    mp.set_property_number("aid", id)
end

function M.disable_audio()
    mp.set_property("aid", "no")
end

function M.step_audio_delay(delta)
    local next_delay = math.floor((d.audio_delay + delta) * 100 + 0.5) / 100
    mp.set_property_number("audio-delay", next_delay)
end

function M.reset_audio_delay()
    mp.set_property_number("audio-delay", 0)
end

function M.set_speed(spd)
    mp.set_property_number("speed", gfx.clamp(spd, 0.25, 4.0))
end

function M.step_speed(delta)
    local next_spd = math.floor((d.speed + delta) * 10 + 0.5) / 10
    M.set_speed(next_spd)
end

function M.set_chapter(idx)
    mp.set_property_number("chapter", idx)
end

function M.toggle_crop()
    mp.commandv("script-binding", "toggle_crop/toggle_crop")
end

function M.toggle_autoskip()
    mp.commandv("script-binding", "smart_skip/toggle_autoskip")
end

function M.silence_skip()
    mp.commandv("script-binding", "smart_skip/silence_skip")
end

function M.undo_seek()
    mp.commandv("script-binding", "undo_redo/undo")
end

function M.redo_seek()
    mp.commandv("script-binding", "undo_redo/redo")
end

function M.toggle_stats()
    mp.commandv("script-binding", "stats/display-stats-toggle")
end

-- =========================================================================
-- Property Observers (zero polling)
-- =========================================================================

function M.init(on_change)
    local function notify(flags)
        if on_change then
            on_change(flags or {})
        end
    end

    mp.observe_property("osd-dimensions", "native", function(_, v)
        if not v then return end
        d.osd_w = v.w or d.osd_w
        d.osd_h = v.h or d.osd_h
        d.ml = v.ml or 0
        d.mr = v.mr or 0
        d.mt = v.mt or 0
        d.mb = v.mb or 0
        notify({ layout = true })
    end)

    mp.observe_property("pause", "bool", function(_, v)
        d.paused = v or false
        notify()
    end)

    mp.observe_property("time-pos", "number", function(_, v)
        d.time_pos = v or 0
        notify()
    end)

    mp.observe_property("duration", "number", function(_, v)
        local prev_hr = d.duration >= 3600
        d.duration = v or 0
        notify((d.duration >= 3600) ~= prev_hr and { layout = true } or nil)
    end)

    mp.observe_property("demuxer-cache-time", "number", function(_, v)
        d.cache_time = v or 0
        notify()
    end)

    mp.observe_property("volume", "number", function(_, v)
        d.volume = v or 0
        notify()
    end)

    mp.observe_property("volume-max", "number", function(_, v)
        d.volume_max = v or 130
        notify()
    end)

    mp.observe_property("mute", "bool", function(_, v)
        d.mute = v or false
        notify({ picker = true })
    end)

    mp.observe_property("speed", "number", function(_, v)
        d.speed = v or 1.0
        notify({ layout = true, picker = true })
    end)

    mp.observe_property("fullscreen", "bool", function(_, v)
        d.fullscreen = v or false
        notify()
    end)

    mp.observe_property("media-title", "string", function(_, v)
        d.title = (v and v ~= "") and v or (mp.get_property("filename") or "")
        notify()
    end)

    mp.observe_property("path", "string", function(_, v)
        d.path = v or ""
        notify({ media = true })
    end)

    mp.observe_property("video-codec", "string", function(_, v)
        d.video_codec = (v and v ~= "") and v:match("^([^%s%(]+)") or ""
        notify()
    end)

    mp.observe_property("container-fps", "number", function(_, v)
        d.fps = v or 0
        notify()
    end)

    mp.observe_property("video-params", "native", function(_, v)
        if not v then
            d.video_w, d.video_h, d.video_dw, d.video_dh, d.is_hdr = 0, 0, 0, 0, false
        else
            d.video_w = v.w or 0
            d.video_h = v.h or 0
            d.video_dw = v.dw or d.video_w
            d.video_dh = v.dh or d.video_h
            d.is_hdr = (v.gamma == "pq" or v.gamma == "hlg")
        end
        d.is_image = mp.get_property_native("current-tracks/video/image") == true
        notify()
    end)

    mp.observe_property("track-list", "native", function(_, v)
        d.tracks = v or {}
        refresh_track_badges()
        notify({ layout = true, picker = true })
    end)

    mp.observe_property("sid", "string", function(_, v)
        d.sid = v
        refresh_track_badges()
        notify({ layout = true, picker = true })
    end)

    mp.observe_property("secondary-sid", "string", function(_, v)
        d.secondary_sid = v
        refresh_track_badges()
        notify({ layout = true, picker = true })
    end)

    mp.observe_property("secondary-sub-pos", "number", function(_, v)
        d.secondary_sub_pos = v or 0
        notify({ picker = true })
    end)

    mp.observe_property("secondary-sub-ass-override", "string", function(_, v)
        d.secondary_sub_ass_override = v or "strip"
        notify({ picker = true })
    end)

    mp.observe_property("sub-scale", "number", function(_, v)
        d.sub_scale = v or 1.0
        notify({ picker = true })
    end)

    mp.observe_property("sub-delay", "number", function(_, v)
        d.sub_delay = v or 0
        notify({ picker = true })
    end)

    mp.observe_property("aid", "string", function(_, v)
        d.aid = v
        refresh_track_badges()
        notify({ layout = true, picker = true })
    end)

    mp.observe_property("audio-delay", "number", function(_, v)
        d.audio_delay = v or 0
        notify({ picker = true })
    end)

    mp.observe_property("chapter-list", "native", function(_, v)
        d.chapters = v or {}
        notify({ picker = true })
    end)

    mp.observe_property("chapter", "number", function(_, v)
        d.chapter_idx = v or -1
        notify({ picker = true })
    end)

    mp.observe_property("video-crop", "string", function(_, v)
        d.video_crop = v or ""
        notify({ picker = true })
    end)

    mp.observe_property("user-data/smart-skip/autoskip", "bool", function(_, v)
        if v ~= nil then
            d.autoskip = v
            notify({ picker = true })
        end
    end)

    mp.observe_property("user-data/undo-redo/can-undo", "bool", function(_, v)
        d.can_undo = v or false
        notify()
    end)

    mp.observe_property("user-data/undo-redo/can-redo", "bool", function(_, v)
        d.can_redo = v or false
        notify()
    end)
end

return M
