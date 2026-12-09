-- Chapter auto-skip (OP/ED/Preview with countdown) and fast async FFmpeg silence skip.

local mp = require("mp")
local utils = require("mp.utils")

local CONFIG = {
    -- Enable automatic chapter skipping on startup
    autoskip_enabled = true,
    -- Countdown seconds before auto-skipping a matched chapter (0 = instant)
    autoskip_countdown = 3,
    -- Lua patterns for chapter titles to auto-skip
    skip_patterns = {
        "^OP",
        " OP$",
        "^Opening",
        "^ED",
        " ED$",
        "^Ending",
        "Credits Start",
        "^PV",
        " PV$",
        "^Preview",
        "Preview Start",
    },
    -- Audio threshold in dB for silence detection (lower = stricter)
    silence_audio_level = -40,
    -- Minimum silence length in seconds to trigger a match
    silence_duration = 0.65,
    -- Ignore silences occurring within this many seconds of starting a skip
    ignore_silence_duration = 5,
    -- Maximum seconds ahead to scan for silence
    max_skip_duration = 180,
    -- Seconds before silence_end to land so dialogue onset isn't clipped
    silence_preroll = 0.15,
    -- OSD message duration in seconds
    osd_duration = 2.5,
}

local autoskip_enabled = CONFIG.autoskip_enabled
local countdown_timer = nil
local countdown_remaining = 0
local countdown_target = nil
local countdown_label = ""

local silence_proc = nil
local silence_req_id = 0

local function kill_timer(t)
    if t then
        t:kill()
    end
    return nil
end

local function show_osd(text, duration)
    mp.osd_message(text, duration or CONFIG.osd_duration)
end

local function format_time(sec)
    sec = math.max(0, math.floor(sec + 0.5))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    return h > 0 and string.format("%d:%02d:%02d", h, m, s) or string.format("%d:%02d", m, s)
end

-- =========================================================================
-- Chapter Auto-Skip with Countdown
-- =========================================================================

local function matches_skip_pattern(title)
    if not title or title == "" then
        return false
    end
    for _, pattern in ipairs(CONFIG.skip_patterns) do
        if title:match(pattern) then
            return true
        end
    end
    return false
end

local function unbind_countdown_keys()
    mp.remove_key_binding("smart_skip_cd_cancel_esc")
    mp.remove_key_binding("smart_skip_cd_cancel_n")
    mp.remove_key_binding("smart_skip_cd_proceed_enter")
    mp.remove_key_binding("smart_skip_cd_proceed_y")
end

local function cancel_countdown(notify)
    if not countdown_timer then
        return
    end
    countdown_timer = kill_timer(countdown_timer)
    countdown_target = nil
    countdown_remaining = 0
    unbind_countdown_keys()
    if notify then
        show_osd("Auto-skip cancelled")
    end
end

local function execute_chapter_skip()
    local target = countdown_target
    local label = countdown_label
    cancel_countdown(false)
    if target == nil then
        return
    end

    local chapters = mp.get_property_native("chapter-list") or {}
    if target < #chapters then
        mp.commandv("no-osd", "set", "chapter", target)
        show_osd("Auto-skipped: " .. label)
    else
        local dur = mp.get_property_number("duration")
        if dur then
            mp.commandv("no-osd", "seek", math.max(0, dur - 0.1), "absolute", "exact")
            show_osd("Auto-skipped to end: " .. label)
        end
    end
end

local function on_chapter_change(_, current)
    cancel_countdown(false)

    if not autoskip_enabled or not current or current < 0 then
        return
    end

    local chapters = mp.get_property_native("chapter-list") or {}
    local idx = current + 1
    if not chapters[idx] or not matches_skip_pattern(chapters[idx].title) then
        return
    end

    -- Skip consecutive matching chapters together (e.g. Ending + Preview)
    local names = {}
    local last_idx = idx
    while chapters[last_idx] and matches_skip_pattern(chapters[last_idx].title) do
        names[#names + 1] = chapters[last_idx].title
        last_idx = last_idx + 1
    end

    countdown_target = last_idx - 1
    countdown_label = table.concat(names, " + ")

    if CONFIG.autoskip_countdown <= 0 then
        execute_chapter_skip()
        return
    end

    countdown_remaining = math.floor(CONFIG.autoskip_countdown)
    show_osd(string.format("Auto-skip: %s in %ds", countdown_label, countdown_remaining), 1.5)

    mp.add_forced_key_binding("esc", "smart_skip_cd_cancel_esc", function()
        cancel_countdown(true)
    end)
    mp.add_forced_key_binding("n", "smart_skip_cd_cancel_n", function()
        cancel_countdown(true)
    end)
    mp.add_forced_key_binding("enter", "smart_skip_cd_proceed_enter", execute_chapter_skip)
    mp.add_forced_key_binding("y", "smart_skip_cd_proceed_y", execute_chapter_skip)

    countdown_timer = mp.add_periodic_timer(1, function()
        countdown_remaining = countdown_remaining - 1
        if countdown_remaining <= 0 then
            execute_chapter_skip()
        else
            show_osd(string.format("Auto-skip: %s in %ds", countdown_label, countdown_remaining), 1.5)
        end
    end)
end

local function toggle_autoskip()
    autoskip_enabled = not autoskip_enabled
    mp.set_property_bool("user-data/smart-skip/autoskip", autoskip_enabled)
    if not autoskip_enabled then
        cancel_countdown(false)
    end
    show_osd("Auto-skip: " .. (autoskip_enabled and "ON" or "OFF"))
end

-- =========================================================================
-- Async FFmpeg Silence Skip (local files)
-- =========================================================================

local function get_local_path()
    local path = mp.get_property("path")
    if not path or path:find("://") then
        return nil
    end
    local wd = mp.get_property("working-directory")
    return wd and utils.join_path(wd, path) or path
end

local function get_audio_stream_index()
    local aid = mp.get_property_number("aid")
    if not aid then
        return nil, "Silence skip: no active audio"
    end
    local idx = 0
    for _, track in ipairs(mp.get_property_native("track-list") or {}) do
        if track.type == "audio" then
            if track.id == aid then
                if track.external then
                    return nil, "Silence skip: external audio unsupported"
                end
                return idx
            end
            if not track.external then
                idx = idx + 1
            end
        end
    end
    return nil, "Silence skip: no embedded audio"
end

local function cancel_silence_skip(notify)
    if not silence_proc then
        return
    end
    silence_req_id = silence_req_id + 1
    mp.abort_async_command(silence_proc)
    silence_proc = nil
    mp.remove_key_binding("smart_skip_silence_cancel")
    if notify then
        show_osd("Silence skip cancelled")
    end
end

local function parse_silence_stderr(stderr)
    local first_start = nil
    for line in (stderr or ""):gmatch("[^\r\n]+") do
        local s_end = tonumber(line:match("silence_end:%s*(%d+%.?%d*)"))
        if s_end and s_end >= CONFIG.ignore_silence_duration then
            return math.max(CONFIG.ignore_silence_duration, s_end - CONFIG.silence_preroll)
        end
        if not first_start then
            local s_start = tonumber(line:match("silence_start:%s*(%d+%.?%d*)"))
            if s_start and s_start >= CONFIG.ignore_silence_duration then
                first_start = s_start
            end
        end
    end
    return first_start
end

local function start_silence_skip()
    if silence_proc then
        cancel_silence_skip(true)
        return
    end

    local file = get_local_path()
    if not file then
        show_osd("Silence skip: local files only")
        return
    end

    local pos = mp.get_property_number("time-pos")
    local dur = mp.get_property_number("duration")
    if not pos or (dur and pos >= dur - CONFIG.ignore_silence_duration) then
        return
    end

    local audio_idx, audio_err = get_audio_stream_index()
    if not audio_idx then
        show_osd(audio_err)
        return
    end

    cancel_countdown(false)
    silence_req_id = silence_req_id + 1
    local req_id = silence_req_id

    local scan_window = CONFIG.max_skip_duration
    if dur then
        scan_window = math.min(scan_window, math.max(1, dur - pos))
    end

    local audio_map = string.format("0:a:%d", audio_idx)
    local filter = string.format("silencedetect=noise=%sdB:d=%s", CONFIG.silence_audio_level, CONFIG.silence_duration)

    mp.add_forced_key_binding("esc", "smart_skip_silence_cancel", function()
        cancel_silence_skip(true)
    end)

    show_osd("Scanning for silence...", 10)

    silence_proc = mp.command_native_async({
        name = "subprocess",
        playback_only = true,
        capture_stderr = true,
        args = {
            "ffmpeg",
            "-hide_banner",
            "-nostats",
            "-ss", string.format("%.3f", pos),
            "-t", string.format("%.3f", scan_window),
            "-i", file,
            "-vn", "-sn", "-dn",
            "-map", audio_map,
            "-af", filter,
            "-f", "null",
            "-",
        },
    }, function(success, result)
        if req_id ~= silence_req_id then
            return
        end
        silence_proc = nil
        mp.remove_key_binding("smart_skip_silence_cancel")

        if not success or not result or result.status ~= 0 then
            show_osd("Silence skip failed")
            return
        end

        local offset = parse_silence_stderr(result.stderr)
        if not offset then
            show_osd("No silence found")
            return
        end

        local target = pos + offset
        if dur then
            target = math.min(target, math.max(0, dur - 0.1))
        end

        mp.commandv("seek", target, "absolute", "exact")
        show_osd("Skipped to " .. format_time(target))
    end)
end

-- =========================================================================
-- Smart Next / Smart Prev (> / <)
-- =========================================================================

local function smart_next()
    if countdown_timer then
        execute_chapter_skip()
        return
    end
    if silence_proc then
        cancel_silence_skip(true)
        return
    end

    local count = mp.get_property_number("chapters", 0)
    local cur = mp.get_property_number("chapter", -1)
    if count > 0 and cur + 1 < count then
        mp.commandv("osd-msg-bar", "add", "chapter", 1)
    else
        start_silence_skip()
    end
end

local function smart_prev()
    if countdown_timer then
        cancel_countdown(true)
        return
    end
    if silence_proc then
        cancel_silence_skip(true)
        return
    end

    local count = mp.get_property_number("chapters", 0)
    local cur = mp.get_property_number("chapter", -1)
    if count > 0 and cur > 0 then
        mp.commandv("osd-msg-bar", "add", "chapter", -1)
    elseif (mp.get_property_number("time-pos") or 0) > 1 then
        mp.commandv("seek", 0, "absolute", "exact")
    end
end

local function cleanup()
    cancel_countdown(false)
    cancel_silence_skip(false)
end

mp.set_property_bool("user-data/smart-skip/autoskip", autoskip_enabled)
mp.observe_property("chapter", "number", on_chapter_change)
mp.observe_property("aid", "string", function() cancel_silence_skip(false) end)
mp.register_event("seek", function() cancel_silence_skip(false) end)
mp.register_event("end-file", cleanup)

mp.add_key_binding(">", "smart_next", smart_next)
mp.add_key_binding("<", "smart_prev", smart_prev)
mp.add_key_binding("?", "silence_skip", start_silence_skip)
mp.add_key_binding("ctrl+.", "toggle_autoskip", toggle_autoskip)
