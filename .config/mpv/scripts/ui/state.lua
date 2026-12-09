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
    pretty_title = nil,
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
    brightness = 0,
    contrast = 0,
    gamma = 0,
    saturation = 0,
    hue = 0,
    sharpen = 0,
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

local function format_bytes(bytes)
    if not bytes or bytes <= 0 then return nil end
    if bytes >= 1073741824 then
        return string.format("%.2f GB", bytes / 1073741824)
    elseif bytes >= 1048576 then
        return string.format("%.1f MB", bytes / 1048576)
    elseif bytes >= 1024 then
        return string.format("%.0f KB", bytes / 1024)
    end
    return string.format("%d B", bytes)
end

local function format_bitrate(bps)
    if not bps or bps <= 0 then return nil end
    if bps >= 1000000 then
        return string.format("%.1f Mbps", bps / 1000000)
    elseif bps >= 1000 then
        return string.format("%.0f kbps", bps / 1000)
    end
    return nil
end

local function format_container(fmt)
    if not fmt or fmt == "" then return nil end
    local map = {
        ["matroska,webm"] = "MKV",
        ["mov,mp4,m4a,3gp,3g2,mj2"] = "MP4",
        ["mpegts"] = "MPEG-TS",
        ["hls"] = "HLS",
        ["avi"] = "AVI",
        ["flv"] = "FLV",
    }
    if map[fmt] then return map[fmt] end
    return (fmt:match("^([^,]+)") or fmt):upper()
end

local function format_primaries(prim, gamma)
    local map = {
        ["bt.709"] = "BT.709",
        ["bt.2020"] = "BT.2020",
        ["bt.601-525"] = "BT.601",
        ["bt.601-625"] = "BT.601",
        ["dci-p3"] = "DCI-P3",
        ["display-p3"] = "P3",
    }
    local p = prim and map[prim] or nil
    if gamma == "pq" then
        return (p and (p .. " ") or "") .. "HDR10 (PQ)"
    elseif gamma == "hlg" then
        return (p and (p .. " ") or "") .. "HLG"
    end
    return p
end

local function format_source_dir(path)
    if not path or path == "" then return nil end
    local host = path:match("^https?://([^/]+)")
    if host then return host end
    local norm = path:gsub("\\", "/")
    local parent = norm:match(".*/([^/]+)/[^/]+$")
    return parent
end

local TECH_TOKENS = {
    "^%d%d%d%d?[PI]$", "^4K$", "^WEB%-?DL$", "^WEBRIP$", "^BLU%-?RAY$",
    "^BDRIP$", "^BRRIP$", "^UHD$", "^REMUX$", "^HDTV$", "^DVDRIP$", "^IMAX$",
    "^HYBRID$", "^PROPER$", "^REPACK$", "^DUAL$", "^MULTI$", "^HDR%d*%+?$",
    "^DOVI$", "^DV$", "^SDR$", "^H%.?26[45]$", "^X26[45]$", "^HEVC$", "^AVC$",
    "^AV1$", "^AAC", "^DDP?", "^DD%+", "^EAC3$", "^AC3$", "^DTS", "^TRUEHD$",
    "^ATMOS$", "^FLAC$", "^OPUS$", "^NF$", "^AMZN$", "^DSNP$", "^CR$",
    "^HMAX$", "^ATVP$", "^MA$", "^HULU$", "^HIDI$",
}

local function is_tech_token(tok)
    local u = tok:upper()
    for _, pat in ipairs(TECH_TOKENS) do
        if u:match(pat) then return true end
    end
    return false
end

local function clean_dots(s)
    if not s or s == "" then return "" end
    s = s:gsub("_", " ")
    local saved = {}
    -- Protect dotted acronyms like P.O.V. and title prefixes like Dr. / Mr.
    s = s:gsub("%f[%a](%a%.%a%.%a[%a%.]*)", function(tok)
        if tok:match("^%a%.%a%.%a") and not tok:match("%a%a") then
            saved[#saved + 1] = tok
            return "\1" .. #saved .. "\1"
        end
        return tok
    end)
    s = s:gsub("%f[%a]([DdMm][rs]s?%.)%s*", function(tok)
        saved[#saved + 1] = tok
        return "\1" .. #saved .. "\1 "
    end)
    s = s:gsub("%.", " ")
    s = s:gsub("\1(%d+)\1", function(i) return saved[tonumber(i)] end)
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("^%-+%s*", ""):gsub("%s*%-+$", "")
    return s
end

local function extract_ep_title(rest)
    if not rest or rest == "" then return nil end
    rest = rest:gsub("^[%. _%-]+", "")
    if rest == "" then return nil end
    local cut = #rest + 1
    local pos = 1
    while pos <= #rest do
        local s, e, tok = rest:find("([^%. _]+)", pos)
        if not s then break end
        if is_tech_token(tok) or tok:match("^%(%d%d%d%d?[pPiI]%)$") or tok:match("^%[%x%x%x%x%x%x%x%x%]$") then
            cut = s
            break
        end
        pos = e + 1
    end
    local cleaned = clean_dots(rest:sub(1, cut - 1))
    return cleaned ~= "" and cleaned or nil
end

local function read_mediasort_parent(path)
    if not path or path == "" or path:match("^https?://") then return nil, nil end
    local norm = path:gsub("\\", "/")
    local dir, parent = norm:match("^(.*/([^/]+))/[^/]+$")
    if not dir or not parent then return nil, nil end
    local f = io.open(dir .. "/.mediasort.json", "r")
    if not f then return nil, nil end
    local content = f:read("*a")
    f:close()
    local kind = content and content:match('"kind"%s*:%s*"(%a+)"') or nil
    if kind ~= "show" and kind ~= "movie" then return nil, nil end
    return parent, kind
end

local function strip_year_suffix(name)
    local base, y = name:match("^(.-)%s*%((%d%d%d%d)%)$")
    local yn = tonumber(y)
    if base and yn and yn >= 1900 and yn <= 2099 then
        return base
    end
    return name
end

-- Pure-Lua filename beautifier; uses sibling .mediasort.json folder title when present
function M.parse_display_title(path, raw_title)
    if not raw_title or raw_title == "" or (path and path:match("^https?://")) then
        return nil
    end
    local ms_folder, ms_kind = read_mediasort_parent(path)
    if ms_folder and ms_kind == "movie" then
        return ms_folder ~= raw_title and ms_folder or nil
    end

    local stem = raw_title:gsub("%.[^%.]+$", "")
    stem = stem:gsub("^%[[^%]]+%]%s*", "")

    -- 1. Standard S01E02 (or S01E02E03 / S01E02-E03)
    local pre, s_num, e_num, rest = stem:match("^(.-)[%. _%-]+[Ss](%d%d?)[Ee](%d%d%d?)(.*)$")
    if s_num and e_num then
        local e2, rest2 = rest:match("^%-?[Ee](%d%d%d?)(.*)$")
        if e2 then rest = rest2 end
        local show = ms_folder and strip_year_suffix(ms_folder) or clean_dots(pre)
        if not ms_folder then
            local base, y = show:match("^(.-)%s+%(?(%d%d%d%d)%)?$")
            local yn = tonumber(y)
            if base and yn and yn >= 1900 and yn <= 2099 then show = base end
        end
        local ep_tag = string.format("S%02dE%02d", tonumber(s_num), tonumber(e_num))
        if e2 then ep_tag = ep_tag .. string.format("-E%02d", tonumber(e2)) end
        local ep_title = extract_ep_title(rest)
        local res = show .. " — " .. ep_tag
        if ep_title then res = res .. " · " .. ep_title end
        return res ~= raw_title and res or nil
    end

    -- 2. Fansub: "Title [S2] - 01[v2][A] (1080p) [CRC]"
    local stripped = stem:gsub("%s*%[[^%]]*%]", ""):gsub("%s*%([^%)]*%)", ""):gsub("%s+$", "")
    local f_pre, f_tail = stripped:match("^(.-)%s+%-%s+(%d+[vV]?%d*[A-Za-z]?)$")
    if f_pre and f_tail then
        local f_ep, f_rest = f_tail:match("^(%d+)(.*)$")
        f_rest = f_rest:gsub("^[vV]%d+", "")
        local suffix = (f_rest:match("^([A-Za-z])$") or ""):upper()
        local s_pre, f_season = f_pre:match("^(.-)%s+[Ss](%d%d?)$")
        local show = ms_folder and strip_year_suffix(ms_folder) or clean_dots(s_pre or f_pre)
        local ep_tag = f_season
            and string.format("S%02dE%02d%s", tonumber(f_season), tonumber(f_ep), suffix)
            or string.format("Ep. %02d%s", tonumber(f_ep), suffix)
        local res = show .. " — " .. ep_tag
        return res ~= raw_title and res or nil
    end

    -- 3. Standalone movie fallback: use the last valid 1900..2099 year (handles "Blade.Runner.2049.2017...")
    local m_pre, m_year = nil, nil
    for pos, y in stem:gmatch("()[%. _%-]+%((%d%d%d%d)%)") do
        local yn = tonumber(y)
        if yn and yn >= 1900 and yn <= 2099 and pos > 1 then
            m_pre, m_year = stem:sub(1, pos - 1), y
        end
    end
    if not m_pre then
        for pos, y in stem:gmatch("()%f[%d](%d%d%d%d)%f[%D]") do
            local yn = tonumber(y)
            local prev_c = pos > 1 and stem:sub(pos - 1, pos - 1) or ""
            local next_c = stem:sub(pos + 4, pos + 4)
            if yn and yn >= 1900 and yn <= 2099 and prev_c:match("[%. _%-]") and (next_c == "" or next_c:match("[%. _%-]")) then
                m_pre, m_year = stem:sub(1, pos - 2), y
            end
        end
    end
    if m_pre and m_year then
        local title = clean_dots(m_pre)
        if title ~= "" then
            local res = string.format("%s (%s)", title, m_year)
            return res ~= raw_title and res or nil
        end
    end

    -- 4. Inside a mediasort folder with non-standard filename
    if ms_folder then
        return ms_folder ~= raw_title and ms_folder or nil
    end
    return nil
end

local info_cache = { ts = -1, key = "", data = nil }

-- On-demand media telemetry snapshot (cached 0.25s during card animations; zero polling while closed)
function M.media_info()
    local now = mp.get_time()
    local key = string.format("%s|%s|%s|%s|%s|%s",
        d.path, tostring(d.sid), tostring(d.secondary_sid), tostring(d.aid), tostring(d.chapter_idx), tostring(d.speed))
    if info_cache.data and info_cache.key == key and (now - info_cache.ts) < 0.25 then
        return info_cache.data
    end

    local title = d.title ~= "" and d.title or "mpv"
    local badge = M.resolution_badge()
    local ends = nil
    if d.duration > 0 then
        local rem = math.max(0, d.duration - d.time_pos) / math.max(0.25, d.speed)
        ends = "Ends " .. os.date("%H:%M", math.floor(os.time() + rem))
        if math.abs(d.speed - 1.0) > 0.01 then
            ends = ends .. " (" .. gfx.format_num(d.speed) .. "x)"
        end
    end

    local rows = {}

    -- Chapter
    if d.chapters and #d.chapters > 0 and d.chapter_idx and d.chapter_idx >= 0 then
        local ch = d.chapters[d.chapter_idx + 1]
        local ch_val = string.format("%d / %d", d.chapter_idx + 1, #d.chapters)
        if ch and ch.title and ch.title ~= "" then
            ch_val = ch_val .. " · " .. ch.title
        end
        rows[#rows + 1] = { label = "CHAPTER", value = ch_val }
    end

    -- Video
    local vp = mp.get_property_native("video-params")
    if d.video_w > 0 or d.video_codec ~= "" then
        local vparts = {}
        if d.video_codec ~= "" then
            local hw = mp.get_property("hwdec-current")
            local dec = (hw and hw ~= "" and hw ~= "no") and hw or "sw"
            vparts[#vparts + 1] = string.format("%s (%s)", d.video_codec:upper(), dec)
        end
        if d.video_w > 0 and d.video_h > 0 then
            local res = string.format("%dx%d", d.video_w, d.video_h)
            if d.video_crop ~= "" then
                res = res .. " [crop]"
            end
            vparts[#vparts + 1] = res
        end
        if d.fps and d.fps > 0 then
            vparts[#vparts + 1] = gfx.format_num(d.fps) .. "fps"
        end
        local pix = vp and (vp["hw-pixelformat"] or vp.pixelformat) or nil
        if pix and pix ~= "" then
            vparts[#vparts + 1] = pix
        end
        local col = vp and format_primaries(vp.primaries, vp.gamma) or nil
        if col then
            vparts[#vparts + 1] = col
        end
        local vbr = format_bitrate(mp.get_property_number("video-bitrate"))
        if vbr then
            vparts[#vparts + 1] = vbr
        end
        if #vparts > 0 then
            rows[#rows + 1] = { label = "VIDEO", value = table.concat(vparts, " · ") }
        end
    end

    -- Audio
    if d.aid and d.aid ~= "no" then
        local aparts = {}
        if d.aud_info ~= "" then
            aparts[#aparts + 1] = d.aud_info
        end
        local ap = mp.get_property_native("audio-params")
        if ap and ap.samplerate and ap.samplerate > 0 then
            local khz = ap.samplerate / 1000
            aparts[#aparts + 1] = gfx.format_num(khz) .. " kHz"
        end
        local abr = format_bitrate(mp.get_property_number("audio-bitrate"))
        if abr then
            aparts[#aparts + 1] = abr
        end
        if d.aud_label and d.aud_label ~= "OFF" then
            aparts[#aparts + 1] = d.aud_label
        end
        if math.abs(d.audio_delay) >= 0.005 then
            aparts[#aparts + 1] = string.format("delay %+dms", math.floor(d.audio_delay * 1000 + 0.5))
        end
        if #aparts > 0 then
            rows[#rows + 1] = { label = "AUDIO", value = table.concat(aparts, " · ") }
        end
    end

    -- Subtitles (only when active)
    local sid = tonumber(d.sid)
    local ssid = tonumber(d.secondary_sid)
    if sid or ssid then
        local sparts = {}
        local function sub_desc(prefix, target_id)
            for _, t in ipairs(d.tracks) do
                if t.type == "sub" and t.id == target_id then
                    local name = (t.title and t.title ~= "") and t.title or (M.lang_code(t.lang) or ("#" .. t.id))
                    local codec = (t.codec and t.codec ~= "") and (" (" .. t.codec:upper() .. ")") or ""
                    return prefix .. " " .. name .. codec
                end
            end
            return nil
        end
        if sid then
            local s1 = sub_desc("1°", sid)
            if s1 then sparts[#sparts + 1] = s1 end
        end
        if ssid then
            local s2 = sub_desc("2°", ssid)
            if s2 then sparts[#sparts + 1] = s2 end
        end
        if math.abs(d.sub_delay) >= 0.05 then
            sparts[#sparts + 1] = string.format("sync %+.1fs", d.sub_delay)
        end
        if math.abs(d.sub_scale - 1.0) >= 0.02 then
            sparts[#sparts + 1] = string.format("%d%%", math.floor(d.sub_scale * 100 + 0.5))
        end
        if #sparts > 0 then
            rows[#rows + 1] = { label = "SUBS", value = table.concat(sparts, " · ") }
        end
    end

    -- Cache & Playback health
    local cparts = {}
    local cache_dur = mp.get_property_number("demuxer-cache-duration")
    local cache_st = mp.get_property_native("demuxer-cache-state")
    local fw_bytes = cache_st and cache_st["fw-bytes"] or nil
    if cache_dur and cache_dur > 0 then
        local cstr = string.format("+%ds", math.floor(cache_dur + 0.5))
        local bstr = format_bytes(fw_bytes)
        if bstr then
            cstr = cstr .. " (" .. bstr .. ")"
        end
        cparts[#cparts + 1] = cstr
    end
    local dropped = (mp.get_property_number("frame-drop-count") or 0)
        + (mp.get_property_number("decoder-frame-drop-count") or 0)
    cparts[#cparts + 1] = string.format("%d dropped", dropped)
    local avsync = mp.get_property_number("avsync")
    if avsync then
        cparts[#cparts + 1] = string.format("A-V %+dms", math.floor(avsync * 1000 + 0.5))
    end
    if #cparts > 0 then
        rows[#rows + 1] = {
            label = "CACHE",
            value = table.concat(cparts, " · "),
            tone = dropped > 0 and "warn" or nil,
        }
    end

    -- Container / File / Source folder
    local fparts = {}
    local fmt = format_container(mp.get_property("file-format"))
    if fmt then fparts[#fparts + 1] = fmt end
    local fsize = format_bytes(mp.get_property_number("file-size"))
    if fsize then fparts[#fparts + 1] = fsize end
    local src_dir = format_source_dir(d.path)
    if src_dir then fparts[#fparts + 1] = src_dir end
    if #fparts > 0 then
        rows[#rows + 1] = { label = "FILE", value = table.concat(fparts, " · ") }
    end

    local snap = {
        title = title,
        pretty_title = d.pretty_title,
        badge = badge,
        ends = ends,
        rows = rows,
    }
    info_cache.ts = now
    info_cache.key = key
    info_cache.data = snap
    return snap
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

local PICTURE_PROPS = { "brightness", "contrast", "gamma", "saturation", "hue", "sharpen" }

function M.picture_modified()
    for _, prop in ipairs(PICTURE_PROPS) do
        if math.abs(d[prop] or 0) >= 0.005 then
            return true
        end
    end
    return false
end

function M.set_picture(prop, val)
    mp.set_property_number(prop, val)
end

function M.reset_picture()
    for _, prop in ipairs(PICTURE_PROPS) do
        mp.set_property_number(prop, 0)
    end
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

    local function refresh_title()
        local is_url = d.path:match("^https?://") ~= nil
        local fname = mp.get_property("filename") or ""
        local mtitle = mp.get_property("media-title") or ""
        if not is_url and fname ~= "" then
            d.title = fname
        else
            d.title = mtitle ~= "" and mtitle or fname
        end
        d.pretty_title = M.parse_display_title(d.path, d.title)
    end

    mp.observe_property("media-title", "string", function()
        refresh_title()
        notify()
    end)

    mp.observe_property("path", "string", function(_, v)
        d.path = v or ""
        refresh_title()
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

    for _, prop in ipairs(PICTURE_PROPS) do
        mp.observe_property(prop, "number", function(_, v)
            d[prop] = v or 0
            notify({ picker = true })
        end)
    end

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
