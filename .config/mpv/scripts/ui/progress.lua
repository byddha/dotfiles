-- Watched episodes, kept apart from the resume position. Syncplay can move a
-- finished episode back to 0:00 before mpv saves its position.
local mp = require("mp")
local msg = require("mp.msg")
local utils = require("mp.utils")

local M = {}
local WATCHED_AT = 0.8
-- Media seconds played past WATCHED_AT, so that a peek at the end does not count.
local MIN_PLAYED = 10
local path, duration, last, played

local function store()
    return mp.command_native({"expand-path", "~~state/watched"})
end

function M.load()
    local watched = {}
    local file = io.open(store(), "r")
    if not file then return watched end
    for line in file:lines() do
        local time, length, name = line:match("^(%d+)\t([%d.]+)\t(.+)$")
        if name then watched[name] = { time = tonumber(time), duration = tonumber(length) } end
    end
    file:close()
    return watched
end

function M.near_end(position, length)
    return position >= length * WATCHED_AT
end

local function mark()
    local name = store()
    local file, err = io.open(name, "a")
    if not file then
        mp.command_native({ name = "subprocess", playback_only = false,
            args = {"mkdir", "-p", (utils.split_path(name))} })
        file, err = io.open(name, "a")
    end
    if not file then return msg.error("Cannot save watched state: " .. err) end
    file:write(string.format("%d\t%.3f\t%s\n", os.time(), duration, path))
    file:close()
end

local function track(_, position)
    if not path or not position then return end
    local step = last and position - last or 0
    last = position
    if step <= 0 or step > 1 or not M.near_end(position, duration) then return end
    played = played + step
    if played >= MIN_PLAYED then
        mark()
        path = nil
    end
end

function M.init(root)
    mp.register_event("file-loaded", function()
        local name = mp.command_native({"normalize-path", mp.get_property("path")})
        duration = mp.get_property_number("duration", 0)
        path = duration > 0 and name:sub(1, #root + 1) == root .. "/" and name or nil
        last, played = nil, 0
    end)
    mp.register_event("end-file", function() path = nil end)
    mp.observe_property("time-pos", "number", track)
end

return M
