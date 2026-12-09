-- Manual black-bar crop toggle (Shift+C) using FFmpeg's cropdetect filter.

local mp = require("mp")
local msg = require("mp.msg")

local CONFIG = {
    -- Black-level threshold for FFmpeg cropdetect (0..255 or fraction)
    detect_limit = "24/255",
    -- Divisor for cropped width/height rounding
    detect_round = 2,
    -- Minimum kept area ratio (0..1) before treating crop as excessive
    detect_min_ratio = 0.5,
    -- Seconds to sample frames before applying crop
    detect_seconds = 1,
}

local FILTER_LABEL = mp.get_script_name() .. "-cropdetect"

local detect_timer = nil
local hwdec_backup = nil

local function remove_cropdetect()
    local vf = mp.get_property_native("vf") or {}
    for _, filter in ipairs(vf) do
        if filter.label == FILTER_LABEL then
            mp.commandv("vf", "remove", "@" .. FILTER_LABEL)
            return
        end
    end
end

local function restore_hwdec()
    if hwdec_backup then
        mp.set_property("hwdec", hwdec_backup)
        hwdec_backup = nil
    end
end

local function cleanup()
    remove_cropdetect()
    if detect_timer then
        detect_timer:kill()
        detect_timer = nil
    end
    restore_hwdec()
end

local function finish_detect()
    local raw = mp.get_property_native("vf-metadata/" .. FILTER_LABEL)
    cleanup()

    if not raw then
        msg.warn("No cropdetect metadata received.")
        return
    end

    local w = tonumber(raw["lavfi.cropdetect.w"])
    local h = tonumber(raw["lavfi.cropdetect.h"])
    local x = tonumber(raw["lavfi.cropdetect.x"])
    local y = tonumber(raw["lavfi.cropdetect.y"])
    local max_w = mp.get_property_native("width")
    local max_h = mp.get_property_native("height")

    if not (w and h and x and y and max_w and max_h) then
        msg.warn("Incomplete cropdetect metadata.")
        return
    end

    local is_effective = x > 0 or y > 0 or w < max_w or h < max_h
    local is_excessive = w < max_w * CONFIG.detect_min_ratio or h < max_h * CONFIG.detect_min_ratio

    if not is_effective or is_excessive then
        mp.commandv("set", "file-local-options/video-crop", "")
        return
    end

    mp.commandv("set", "file-local-options/video-crop", string.format("%dx%d+%d+%d", w, h, x, y))
end

local function start_detect()
    if mp.get_property_native("current-tracks/video/image") ~= false then
        msg.warn("autocrop only works on videos.")
        return
    end

    local remaining = mp.get_property_native("playtime-remaining")
    if not remaining or remaining <= CONFIG.detect_seconds + 1 then
        msg.warn("Not enough playtime remaining to detect crop.")
        return
    end

    local hwdec_current = mp.get_property("hwdec-current", "no")
    if hwdec_current ~= "no" and not hwdec_current:find("-copy$") then
        hwdec_backup = mp.get_property("hwdec")
        mp.set_property("hwdec", "no")
    end

    local filter_spec = string.format(
        "@%s:cropdetect=limit=%s:round=%d:reset=0:skip=0",
        FILTER_LABEL,
        CONFIG.detect_limit,
        CONFIG.detect_round
    )
    mp.commandv("vf", "pre", filter_spec)
    detect_timer = mp.add_timeout(CONFIG.detect_seconds, finish_detect)
end

local function toggle_crop()
    if mp.get_property("video-crop", "") ~= "" then
        mp.commandv("set", "file-local-options/video-crop", "")
        return
    end

    if detect_timer then
        return
    end

    start_detect()
end

mp.add_key_binding("C", "toggle_crop", toggle_crop)
mp.register_event("end-file", cleanup)
