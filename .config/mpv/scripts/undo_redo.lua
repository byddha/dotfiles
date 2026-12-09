-- Seek history undo/redo (Ctrl+Z / Ctrl+Y) with debounce grouping and zero polling.

local mp = require("mp")

local CONFIG = {
    -- Seconds to group rapid consecutive seeks into a single undo step
    debounce_seconds = 0.5,
    -- Ignore tiny seeks smaller than this many seconds
    min_seek_delta = 1.0,
    -- Maximum number of undo steps to keep per file
    max_history = 100,
    -- Show OSD feedback messages on undo/redo
    osd_messages = true,
}

local history = {}
local redo_stack = {}
local last_pos = nil
local is_seeking = false
local pending_origin = nil
local debounce_timer = nil
local ignore_next_seek = false
local ignore_failsafe = nil

local function cancel_timer(t)
    if t then
        t:kill()
    end
    return nil
end

local function notify(text)
    if CONFIG.osd_messages then
        mp.osd_message(text)
    end
end

local function has_pending_undo()
    if not pending_origin then
        return false
    end
    local cur = mp.get_property_number("time-pos")
    return cur ~= nil and math.abs(cur - pending_origin) >= CONFIG.min_seek_delta
end

local function sync_state()
    mp.set_property_bool("user-data/undo-redo/can-undo", #history > 0 or has_pending_undo())
    mp.set_property_bool("user-data/undo-redo/can-redo", #redo_stack > 0)
end

local function reset()
    debounce_timer = cancel_timer(debounce_timer)
    ignore_failsafe = cancel_timer(ignore_failsafe)
    history = {}
    redo_stack = {}
    last_pos = nil
    is_seeking = false
    pending_origin = nil
    ignore_next_seek = false
    sync_state()
end

local function push_history(pos)
    history[#history + 1] = pos
    if #history > CONFIG.max_history then
        table.remove(history, 1)
    end
end

local function commit_pending_seek()
    debounce_timer = cancel_timer(debounce_timer)
    local origin = pending_origin
    pending_origin = nil

    local cur = mp.get_property_number("time-pos")
    if origin and cur and math.abs(cur - origin) >= CONFIG.min_seek_delta then
        push_history(origin)
        redo_stack = {}
    end
    if cur then
        last_pos = cur
    end
    sync_state()
end

local function jump_to(target)
    target = math.max(0, target)
    ignore_next_seek = true
    ignore_failsafe = cancel_timer(ignore_failsafe)
    ignore_failsafe = mp.add_timeout(0.3, function()
        ignore_next_seek = false
        ignore_failsafe = nil
    end)
    last_pos = target
    mp.commandv("seek", target, "absolute", "exact")
end

local function undo()
    local cur = mp.get_property_number("time-pos")
    if not cur then
        return
    end

    if has_pending_undo() then
        debounce_timer = cancel_timer(debounce_timer)
        local target = pending_origin
        pending_origin = nil
        redo_stack[#redo_stack + 1] = cur
        sync_state()
        jump_to(target)
        notify("Undo")
        return
    elseif pending_origin then
        debounce_timer = cancel_timer(debounce_timer)
        pending_origin = nil
        sync_state()
    end

    if #history == 0 then
        notify("No undo")
        return
    end

    local target = table.remove(history)
    redo_stack[#redo_stack + 1] = cur
    sync_state()
    jump_to(target)
    notify("Undo")
end

local function redo()
    local cur = mp.get_property_number("time-pos")
    if not cur then
        return
    end

    if pending_origin then
        commit_pending_seek()
    end

    if #redo_stack == 0 then
        notify("No redo")
        return
    end

    local target = table.remove(redo_stack)
    push_history(cur)
    sync_state()
    jump_to(target)
    notify("Redo")
end

mp.observe_property("seeking", "bool", function(_, value)
    is_seeking = value or false
    if not is_seeking then
        if not debounce_timer and not ignore_next_seek then
            local cur = mp.get_property_number("time-pos")
            if cur then
                last_pos = cur
            end
        elseif pending_origin then
            sync_state()
        end
    end
end)

mp.observe_property("time-pos", "number", function(_, value)
    if value and not is_seeking and not debounce_timer and not ignore_next_seek then
        last_pos = value
    end
end)

mp.register_event("seek", function()
    if ignore_next_seek then
        ignore_next_seek = false
        ignore_failsafe = cancel_timer(ignore_failsafe)
        return
    end

    if not pending_origin and last_pos then
        pending_origin = last_pos
        sync_state()
    end

    debounce_timer = cancel_timer(debounce_timer)
    debounce_timer = mp.add_timeout(CONFIG.debounce_seconds, commit_pending_seek)
end)

mp.register_event("file-loaded", function()
    reset()
    last_pos = mp.get_property_number("time-pos")
end)

mp.register_event("end-file", reset)

sync_state()
mp.add_key_binding("ctrl+z", "undo", undo)
mp.add_key_binding("ctrl+y", "redo", redo)
