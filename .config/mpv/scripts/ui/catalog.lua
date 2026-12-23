-- Local MediaSort folders and mpv's path-based watch_later files.
local mp = require("mp")
local utils = require("mp.utils")
local ffi = require("ffi")
local progress = require("progress")
local glib = ffi.load("libglib-2.0.so.0")

ffi.cdef[[
char *g_compute_checksum_for_string(int type, const char *str, long length);
void g_free(void *ptr);
]]

local M = {}
M.root = "/mnt/storage/Media"
local VIDEO = { mkv=true, mp4=true, avi=true, m4v=true, webm=true, mov=true, ts=true }
M.categories = {
    { label = "All" },
    { label = "Anime", folder = "Anime" },
    { label = "TV Shows", folder = "TV Show" },
    { label = "Movies", folder = "Movie", movie = true },
}

local function md5(value)
    local hash = glib.g_compute_checksum_for_string(0, value, -1)
    local result = ffi.string(hash)
    glib.g_free(hash)
    return result
end

local function position(path, current, watch_dir)
    if path == current then return mp.get_property_number("time-pos", 0), math.huge end

    -- mpv uses the uppercase MD5 of the absolute filename by default.
    local filename = watch_dir .. md5(path):upper()
    local file = io.open(filename, "r")
    if not file then return end
    local seconds
    for line in file:lines() do
        seconds = tonumber(line:match("^start=(.+)"))
        if seconds then break end
    end
    file:close()
    local info = seconds and utils.file_info(filename)
    if info then return seconds, info.mtime end
end

local function episode(name)
    local season, number, title = name:match("[Ss](%d+)[Ee](%d+)(.*)")
    if number then
        title = title:gsub("%.%w+$", ""):gsub("[._]", " "):gsub(" %d%d%d+p.*", ""):gsub("^%s+", "")
    else
        -- Fansubs often use absolute numbering, e.g. "Series S2 - 013 [1080p]".
        season = name:match(" S(%d+) %- ")
        number = name:match(" %- (%d+)") or name:match("^(%d+)")
        title = number and ("Episode " .. tonumber(number)) or name
    end
    return {
        season = tonumber(season) or 0,
        number = tonumber(number) or 0,
        code = (season and "S" .. season .. "  " or "") .. (number and "E" .. number or "•"),
        title = title ~= "" and title or name,
    }
end

local function episode_order(a, b)
    if a.season ~= b.season then return a.season < b.season end
    if a.number ~= b.number then return a.number < b.number end
    return a.path < b.path
end

local character = "[%z\1-\127\194-\244][\128-\191]*"

local function normalize(text)
    return (text:gsub("[%s%p]+", " "):gsub("^ ", ""):gsub(" $", ""))
end

local function search_key(title, year)
    local name = normalize(title)
    local text = year and name .. " " .. year or name
    local starts, last = {}, ""
    for pos, char in text:gmatch("()(" .. character .. ")") do
        if last == "" or last == " " or (last:match("%l") and char:match("%u")) then
            starts[pos] = true
        end
        last = char
    end
    return { name = name:lower(), text = text:lower(), starts = starts }
end

local function next_unwatched(files, latest)
    local passed = false
    for _, file in ipairs(files) do
        if passed and not file.watched then return file end
        passed = passed or file == latest
    end
end

local function read_title(category, name, current, watch_dir, watched)
    local dir = utils.join_path(M.root .. "/" .. category.folder, name)
    local title, year = name:match("^(.*) %((%d%d%d%d)%)$")
    local item = {
        category = category,
        name = title or name,
        sort_name = name:lower(),
        search = search_key(title or name, year),
        metadata = year and year .. "   ·   " .. category.folder or category.folder,
        poster = dir .. "/.poster.png",
        files = {},
    }
    local files = utils.readdir(dir, "files")
    local info = utils.file_info(item.poster)
    if info and info.is_file then
        item.poster_id = md5(table.concat({item.poster, info.mtime, info.size}, ":"))
    end
    local latest, newest = nil, -1
    for _, filename in ipairs(files or {}) do
        if VIDEO[filename:lower():match("%.(%w+)$")] then
            local file = category.movie and { title = filename:gsub("%.%w+$", "") } or episode(filename)
            file.path = utils.join_path(dir, filename)
            local seconds, modified = position(file.path, current, watch_dir)
            local done = watched[file.path]
            file.position, file.watched = seconds, done ~= nil
            file.restart = done and seconds and progress.near_end(seconds, done.duration)
            modified = math.max(modified or -1, done and done.time or -1)
            if modified > newest then
                latest, newest = file, modified
            end
            table.insert(item.files, file)
        end
    end
    table.sort(item.files, episode_order)
    if latest and latest.watched then latest = next_unwatched(item.files, latest) end
    item.resume = latest
    if category.movie then
        for i, file in ipairs(item.files) do file.code = tostring(i) end
    end
    return item, files ~= nil
end

local function alphabetical(a, b)
    if a.sort_name ~= b.sort_name then return a.sort_name < b.sort_name end
    return a.poster < b.poster
end

function M.scan()
    local items, complete = {}, true
    local current = mp.get_property("path")
    if current then current = mp.command_native({"normalize-path", current}) end
    local watch_dir = mp.command_native({"expand-path", "~~state/watch_later/"})
    local watched = progress.load()
    for _, category in ipairs(M.categories) do
        if category.folder then
            local names = utils.readdir(M.root .. "/" .. category.folder, "dirs")
            if not names then complete = false end
            for _, name in ipairs(names or {}) do
                local item, readable = read_title(category, name, current, watch_dir, watched)
                if not readable then complete = false end
                table.insert(items, item)
            end
        end
    end
    table.sort(items, alphabetical)
    return items, complete
end

-- Keep the best alignment ending at each character. A later word initial
-- can beat an earlier mid-word match, especially for abbreviations.
local function fuzzy_score(key, query)
    local previous, best
    for wanted in query:gmatch(character) do
        local scores, adjacent, gap = {}, nil, nil
        best = nil
        for pos, char in key.text:gmatch("()(" .. character .. ")") do
            if char == wanted then
                local score = not previous and (1 - pos) or gap
                if adjacent then score = math.max(score or -math.huge, adjacent + 6) end
                if score then
                    score = score + (key.starts[pos] and 8 or 0)
                    scores[pos] = score
                    best = math.max(best or -math.huge, score)
                end
            end
            if gap then gap = gap - 2 end
            if adjacent then gap = math.max(gap or -math.huge, adjacent - 2) end
            adjacent = previous and previous[pos]
        end
        if not best then return end
        previous = scores
    end
    return best
end

local function rank(key, query, compact)
    if key.name == query then return 5, 0 end
    local first = key.text:find(query, 1, true)
    if first == 1 then return 4, 0 end
    if first then
        local pos = first
        while pos do
            if key.starts[pos] then return 3, -pos end
            pos = key.text:find(query, pos + 1, true)
        end
        return 2, -first
    end
    local score = fuzzy_score(key, compact)
    if score then return 1, score end
end

function M.filter(items, tab, query)
    local category = M.categories[tab]
    local result, ranks = {}, {}
    query = normalize(query:lower())
    local compact = query:gsub(" ", "")
    for _, item in ipairs(items) do
        if not category.folder or category == item.category then
            if query == "" then
                table.insert(result, item)
            else
                local tier, score = rank(item.search, query, compact)
                if tier then
                    ranks[item] = { tier = tier, score = score }
                    table.insert(result, item)
                end
            end
        end
    end
    if query ~= "" then
        table.sort(result, function(a, b)
            local x, y = ranks[a], ranks[b]
            if x.tier ~= y.tier then return x.tier > y.tier end
            if x.score ~= y.score then return x.score > y.score end
            if #a.search.name ~= #b.search.name then return #a.search.name < #b.search.name end
            return alphabetical(a, b)
        end)
    end
    return result
end

return M
