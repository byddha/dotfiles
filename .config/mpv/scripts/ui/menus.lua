-- Declarative menu data providers for Subtitles, Audio, Speed, More Tools, and Chapters.

local gfx = require("gfx")
local state = require("state")

local M = {}

local function format_signed(val, fmt, zero_str)
    if math.abs(val) < 0.001 then
        return zero_str
    end
    return string.format(fmt, val)
end

function M.subtitles()
    local d = state.data
    local cur_p = tonumber(d.sid)
    local cur_s = tonumber(d.secondary_sid)
    local items = {}

    for _, t in ipairs(d.tracks) do
        if t.type == "sub" then
            local is_p = (cur_p == t.id)
            local is_s = (cur_s == t.id)
            local lang = state.lang_code(t.lang)
            local label = (t.title and t.title ~= "") and t.title
                or (lang and ("Track " .. t.id .. " (" .. lang .. ")"))
                or ("Subtitle #" .. t.id)

            local parts = {}
            if t.lang and t.lang ~= "" then parts[#parts + 1] = t.lang:upper() end
            if t.codec and t.codec ~= "" then parts[#parts + 1] = t.codec:upper() end
            if t.default then parts[#parts + 1] = "default" end
            if t.forced then parts[#parts + 1] = "forced" end
            if t.external then parts[#parts + 1] = "external" end

            items[#items + 1] = {
                id = t.id,
                label = label,
                meta = table.concat(parts, "  ·  "),
                selected = is_p or is_s,
                accent = is_p and "blue" or (is_s and "amber" or nil),
                actions = {
                    { id = "primary", label = "1°", active = is_p, tone = "blue" },
                    { id = "secondary", label = "2°", active = is_s, tone = "amber" },
                },
                on_select = function(it) state.set_primary_sub(it.id) end,
                on_secondary = function(it) state.set_secondary_sub(it.id) end,
                on_action = function(it, act_id)
                    if act_id == "primary" then
                        state.set_primary_sub(it.id)
                    elseif act_id == "secondary" then
                        state.set_secondary_sub(it.id)
                    end
                end,
            }
        end
    end

    local sec_bottom = (tonumber(d.secondary_sub_pos) or 0) >= 50
    local sec_ass_full = (d.secondary_sub_ass_override == "no")
    local scale_pct = math.floor(d.sub_scale * 100 + 0.5)
    local delay_str = format_signed(d.sub_delay, "%+.1fs", "0.0s")

    return {
        title = "Subtitles",
        hint = "1° Main  ·  2° Secondary",
        empty_text = "No subtitle tracks",
        keep_open = true,
        width = 400,
        items = items,
        footer_rows = {
            {
                { label = "−", weight = 0.55, on_click = function() state.step_sub_scale(-0.05) end },
                {
                    label = "Size " .. scale_pct .. "%",
                    weight = 1.6,
                    active = scale_pct ~= 100,
                    on_click = function() state.reset_sub_scale() end,
                },
                { label = "+", weight = 0.55, gap_after = 10, on_click = function() state.step_sub_scale(0.05) end },
                { label = "−", weight = 0.55, on_click = function() state.step_sub_delay(-0.1) end },
                {
                    label = "Sync " .. delay_str,
                    weight = 1.6,
                    active = math.abs(d.sub_delay) >= 0.05,
                    on_click = function() state.reset_sub_delay() end,
                },
                { label = "+", weight = 0.55, on_click = function() state.step_sub_delay(0.1) end },
            },
            {
                {
                    label = "Swap 1°↔2°",
                    weight = 1.25,
                    disabled = (not cur_p and not cur_s),
                    on_click = state.swap_subs,
                },
                {
                    label = sec_ass_full and "2° ASS: On" or "2° ASS: Strip",
                    weight = 1.3,
                    active = sec_ass_full,
                    tone = "amber",
                    on_click = state.toggle_sec_ass,
                },
                {
                    label = sec_bottom and "2° Bot" or "2° Top",
                    weight = 0.9,
                    active = sec_bottom,
                    tone = "amber",
                    on_click = state.toggle_sec_pos,
                },
                {
                    label = "Off",
                    weight = 0.65,
                    disabled = (not cur_p and not cur_s),
                    on_click = state.disable_subs,
                },
            },
        },
    }
end

function M.audio()
    local d = state.data
    local cur_a = tonumber(d.aid)
    local items = {}

    for _, t in ipairs(d.tracks) do
        if t.type == "audio" then
            local is_a = (cur_a == t.id)
            local lang = state.lang_code(t.lang)
            local label = (t.title and t.title ~= "") and t.title
                or (lang and ("Audio " .. t.id .. " (" .. lang .. ")"))
                or ("Audio #" .. t.id)

            local parts = {}
            if t.lang and t.lang ~= "" then parts[#parts + 1] = t.lang:upper() end
            if t.codec and t.codec ~= "" then parts[#parts + 1] = t.codec:upper() end
            local ch = t["demux-channel-count"]
            if ch then
                local ch_map = { [2] = "2.0", [6] = "5.1", [8] = "7.1" }
                parts[#parts + 1] = ch_map[ch] or (tostring(ch) .. "ch")
            end
            if t["demux-samplerate"] then
                parts[#parts + 1] = string.format("%.1fkHz", t["demux-samplerate"] / 1000)
            end
            if t.default then parts[#parts + 1] = "default" end

            items[#items + 1] = {
                id = t.id,
                label = label,
                meta = table.concat(parts, "  ·  "),
                selected = is_a,
                accent = is_a and "blue" or nil,
                on_select = function(it) state.set_audio(it.id) end,
            }
        end
    end

    return {
        title = "Audio",
        hint = tostring(#items) .. " tracks",
        empty_text = "No audio tracks",
        keep_open = false,
        width = 350,
        items = items,
        footer_rows = {
            {
                {
                    label = d.mute and "Unmute" or "Mute",
                    active = d.mute,
                    tone = "red",
                    on_click = state.toggle_mute,
                },
                {
                    label = "Disable Audio",
                    disabled = not cur_a,
                    on_click = state.disable_audio,
                },
            },
        },
    }
end

function M.speed()
    local d = state.data
    local presets = { 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0 }
    local items = {}

    for _, spd in ipairs(presets) do
        local is_cur = math.abs(d.speed - spd) < 0.015
        items[#items + 1] = {
            id = spd,
            label = gfx.format_num(spd) .. "x" .. (spd == 1.0 and "  (Normal)" or ""),
            selected = is_cur,
            accent = is_cur and "blue" or nil,
            on_select = function(it) state.set_speed(it.id) end,
        }
    end

    return {
        title = "Speed",
        hint = gfx.format_num(d.speed) .. "x",
        keep_open = true,
        width = 240,
        items = items,
        footer_rows = {
            {
                { label = "−0.1x", on_click = function() state.step_speed(-0.1) end },
                {
                    label = "1.0x",
                    active = math.abs(d.speed - 1.0) < 0.015,
                    on_click = function() state.set_speed(1.0) end,
                },
                { label = "+0.1x", on_click = function() state.step_speed(0.1) end },
            },
        },
    }
end

function M.chapters(go_back)
    local d = state.data
    local items = {}

    for i, ch in ipairs(d.chapters) do
        local is_cur = (d.chapter_idx == (i - 1))
        items[#items + 1] = {
            id = i - 1,
            label = (ch.title and ch.title ~= "") and ch.title or ("Chapter " .. i),
            right_text = gfx.format_time(ch.time or 0),
            selected = is_cur,
            accent = is_cur and "blue" or nil,
            on_select = function(it) state.set_chapter(it.id) end,
        }
    end

    local footer_rows = nil
    if go_back then
        footer_rows = {
            { { label = "← Back to Tools", on_click = go_back } },
        }
    end

    return {
        title = "Chapters",
        hint = tostring(#items) .. " chapters",
        empty_text = "No chapters in this file",
        keep_open = false,
        width = 340,
        items = items,
        footer_rows = footer_rows,
    }
end

function M.picture(go_back)
    local d = state.data
    local modified = state.picture_modified()

    local function fmt_int(v)
        local n = math.floor(v + 0.5)
        return n == 0 and "0" or string.format("%+d", n)
    end

    local function fmt_dec(v)
        if math.abs(v) < 0.005 then return "0.00" end
        return string.format("%+.2f", v)
    end

    local function eq_item(label, prop, min_v, max_v, step_v, fmt)
        local val = d[prop] or 0
        local changed = math.abs(val) >= 0.005
        return {
            label = label,
            selected = changed,
            accent = changed and "blue" or nil,
            keep_open = true,
            slider = {
                min = min_v,
                max = max_v,
                step = step_v,
                default = 0,
                value = val,
                format = fmt,
                on_change = function(v) state.set_picture(prop, v) end,
            },
        }
    end

    local footer_row = {}
    if go_back then
        footer_row[#footer_row + 1] = { label = "← Back to Tools", weight = 1.3, on_click = go_back }
    end
    footer_row[#footer_row + 1] = {
        label = "Reset All",
        weight = 1.0,
        disabled = not modified,
        tone = "red",
        on_click = state.reset_picture,
    }

    return {
        title = "Picture",
        hint = "Right-click resets",
        keep_open = true,
        width = 330,
        items = {
            eq_item("Brightness", "brightness", -100, 100, 2, fmt_int),
            eq_item("Contrast", "contrast", -100, 100, 2, fmt_int),
            eq_item("Gamma", "gamma", -100, 100, 2, fmt_int),
            eq_item("Saturation", "saturation", -100, 100, 2, fmt_int),
            eq_item("Hue", "hue", -100, 100, 2, fmt_int),
            eq_item("Sharpen", "sharpen", -1.0, 1.0, 0.05, fmt_dec),
        },
        footer_rows = { footer_row },
    }
end

function M.more(open_chapters, open_picture)
    local d = state.data
    local ch_count = #d.chapters
    local pic_mod = state.picture_modified()
    local crop_on = d.video_crop ~= ""
    local aud_delay_ms = math.floor(d.audio_delay * 1000 + 0.5)
    local aud_delay_str = aud_delay_ms == 0 and "0ms" or string.format("%+dms", aud_delay_ms)

    local items = {
        {
            id = "chapters",
            label = "Chapters",
            right_text = ch_count > 0 and tostring(ch_count) or "None",
            chevron = ch_count > 0,
            keep_open = true,
            on_select = function()
                if ch_count > 0 and open_chapters then
                    open_chapters()
                end
            end,
        },
        {
            id = "picture",
            label = "Picture",
            right_text = pic_mod and "Modified" or "Default",
            selected = pic_mod,
            accent = pic_mod and "blue" or nil,
            chevron = true,
            keep_open = true,
            on_select = function()
                if open_picture then
                    open_picture()
                end
            end,
        },
        {
            id = "crop",
            label = "Crop Black Bars",
            right_text = crop_on and "On" or "Off",
            selected = crop_on,
            accent = crop_on and "green" or nil,
            keep_open = true,
            on_select = state.toggle_crop,
        },
        {
            id = "autoskip",
            label = "Auto-Skip OP/ED",
            right_text = d.autoskip and "On" or "Off",
            selected = d.autoskip,
            accent = d.autoskip and "blue" or nil,
            keep_open = true,
            on_select = state.toggle_autoskip,
        },
        {
            id = "silence",
            label = "Silence Skip",
            right_text = "?",
            on_select = state.silence_skip,
        },
        {
            id = "audio_delay",
            label = "Audio Delay",
            keep_open = true,
            actions = {
                { id = "dn", label = "−", tone = "muted" },
                { id = "reset", label = aud_delay_str, active = aud_delay_ms ~= 0, tone = "blue" },
                { id = "up", label = "+", tone = "muted" },
            },
            on_action = function(_, act_id)
                if act_id == "dn" then
                    state.step_audio_delay(-0.05)
                elseif act_id == "up" then
                    state.step_audio_delay(0.05)
                else
                    state.reset_audio_delay()
                end
            end,
        },
        {
            id = "stats",
            label = "Stats Overlay",
            on_select = state.toggle_stats,
        },
    }

    return {
        title = "Tools",
        hint = "Rare Actions",
        keep_open = false,
        width = 310,
        items = items,
    }
end

return M
