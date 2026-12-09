-- Automatic English dialogue subtitle selection (prefers clean dialogue -> SDH -> forced/any).

local mp = require("mp")
local msg = require("mp.msg")

local CONFIG = {
    -- Preferred subtitle language patterns in priority order (Lua patterns, lowercase)
    langs = { "^en%-us$", "^eng?$", "^en%-", "^und$" },
    -- Title keywords that identify non-dialogue tracks (signs/songs/forced)
    non_dialogue_keywords = { "sign", "song", "forced" },
    -- Title keywords that identify hearing-impaired / SDH tracks
    sdh_keywords = { "sdh", "%f[%w]cc%f[%W]", "hearing" },
}

local track_auto_selection = true

local function has_keyword(title, keywords)
    local lower = (title or ""):lower()
    for _, word in ipairs(keywords) do
        if lower:find(word) then
            return true
        end
    end
    return false
end

local function matches_lang(sub, pattern)
    return (sub.lang or "und"):lower():find(pattern) ~= nil
end

local function is_non_dialogue(sub)
    return sub.forced == true or has_keyword(sub.title, CONFIG.non_dialogue_keywords)
end

local function is_sdh(sub)
    return sub["hearing-impaired"] == true or has_keyword(sub.title, CONFIG.sdh_keywords)
end

-- Priority tiers (first matching track wins)
local TIERS = {
    -- 1. Clean full English dialogue (no forced/signs, no SDH)
    function(sub)
        return not is_non_dialogue(sub) and not is_sdh(sub)
    end,
    -- 2. Full English dialogue including SDH (still avoids forced/signs-only tracks)
    function(sub)
        return not is_non_dialogue(sub)
    end,
    -- 3. Any matching English/untagged fallback (forced/signs if nothing else exists)
    function()
        return true
    end,
}

local function pick_subtitle()
    if not track_auto_selection or mp.get_property("options/sid") ~= "auto" then
        return
    end

    local tracks = mp.get_property_native("track-list", {})
    local subs = {}
    local has_audio = false

    for _, track in ipairs(tracks) do
        if track.type == "audio" then
            has_audio = true
        elseif track.type == "sub" then
            subs[#subs + 1] = track
        end
    end

    if #subs == 0 then
        return
    end

    if not has_audio or mp.get_property("options/aid") == "no" then
        mp.set_property("file-local-options/sid", "no")
        return
    end

    for _, tier_ok in ipairs(TIERS) do
        for _, lang in ipairs(CONFIG.langs) do
            for _, sub in ipairs(subs) do
                if matches_lang(sub, lang) and tier_ok(sub) then
                    if mp.get_property_number("sid") ~= sub.id then
                        msg.verbose(string.format("selecting sid=%d (%s | %s)", sub.id, sub.lang or "und", sub.title or ""))
                        mp.set_property("file-local-options/sid", sub.id)
                    end
                    return
                end
            end
        end
    end
end

mp.observe_property("track-auto-selection", "bool", function(_, value)
    track_auto_selection = value
end)

mp.add_hook("on_preloaded", 30, pick_subtitle)
