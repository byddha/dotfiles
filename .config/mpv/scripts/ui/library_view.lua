local gfx = require("gfx")
local cairo = gfx.cairo
local colors = require("theme").style.colors
local categories = require("catalog").categories
local posters = require("posters")

local M = {}
local canvas = gfx.create_canvas(48)
local font = "Atkinson Hyperlegible Next SemiBold "
local bg, panel, light = colors.bg, colors.bg_btn, colors.border
local white, muted, orange = colors.fg, colors.fg_muted, colors.accent
local margin, grid_top, gap = 48, 157, 22
local list_top, row_height = 235, 57
local cr, scale, width, height
local targets, cards, title_left

local function box(x, y, w, h, radius, color)
    gfx.rounded_rect(cr, x, y, w, h, radius)
    gfx.set_color(cr, color)
    cairo.cairo_fill(cr)
end

local function label(text, x, y, size, color, max_width, align)
    return gfx.draw_text(cr, text, x, y, font .. size .. "px", color, 1, max_width, align)
end

local function target(action, x, y, w, h, index)
    local rect = { action = action, x = x, y = y, w = w, h = h, index = index }
    targets[#targets + 1] = rect
    return rect
end

function M.hit(x, y)
    if not targets then return end
    for _, rect in ipairs(targets) do
        if gfx.in_rect(x / scale, y / scale, rect) then return rect end
    end
end

local function commit()
    gfx.commit_canvas(canvas, 0, 0)
end

local function paint_poster(card)
    local x, y, w, h = card.x, card.y, card.w, card.h
    cairo.cairo_save(cr)
    gfx.rounded_rect(cr, x, y, w, h, 7)
    cairo.cairo_clip(cr)
    posters.paint(cr, card)
    cairo.cairo_restore(cr)

    local item = card.item
    if item.resume then
        local text = item.category.movie and "Resume" or item.resume.code
        local tw = gfx.measure_text(text, font .. "14px")
        box(x + 9, y + h - 38, tw + 34, 29, 5, colors.ink)
        gfx.icon_play_pause(cr, x + 22, y + h - 24, 12, 1, orange, 1)
        label(text, x + 34, y + h - 24, 14, white)
    end
end

local function poster(item, x, y, w, h)
    local card = { item = item, x = x, y = y, w = w, h = h }
    box(x, y, w, h, 7, panel)
    paint_poster(card)
    return card
end

local function caption(card, selected)
    local x, y, w, h = card.x, card.y, card.w, card.h
    -- Clear only the old outline and caption. Leave the poster pixels intact.
    gfx.rounded_rect(cr, x - 4.5, y - 4.5, w + 9, h + 9, 10)
    gfx.set_color(cr, selected and orange or bg)
    cairo.cairo_set_line_width(cr, selected and 3 or 6)
    cairo.cairo_stroke(cr)
    box(x - 1, y + h + 8, w + 2, 27, 0, bg)
    label(card.item.name, x, y + h + 23, 17, selected and orange or white, w)
end

local function selected_title(item)
    local available = width - margin - title_left
    box(title_left - 2, 78, available + 4, 56, 0, bg)
    gfx.draw_title(cr, item.name, width - margin, 106, font .. "20px", orange, available, 50)
end

local function header(state)
    local heading = label("Library", margin, 49, 35, white)
    label(tostring(#state.items), heading + 64, 51, 19, muted)

    local x = width - 402
    box(x, 26, 302, 46, 9, state.typing and orange or light)
    box(x + 1, 27, 300, 44, 8, panel)
    gfx.set_color(cr, state.typing and orange or muted)
    cairo.cairo_set_line_width(cr, 2)
    cairo.cairo_arc(cr, x + 22, 47, 7, 0, math.pi * 2)
    cairo.cairo_move_to(cr, x + 27, 52)
    cairo.cairo_line_to(cr, x + 33, 58)
    cairo.cairo_stroke(cr)
    if state.select_all then
        local tw = gfx.measure_text(state.query, font .. "17px", 214)
        box(x + 43, 36, tw + 6, 26, 3, orange)
        label(state.query, x + 46, 49, 17, bg, 214)
    else
        local text = state.typing and state.query .. "│" or state.query
        label(text == "" and "Search library" or text, x + 46, 49, 17, text == "" and muted or white, 214)
    end
    label(state.query == "" and "/" or "×", x + 279, 49, 20, muted, nil, "center")
    target("search", x, 26, 260, 46)
    target("clear", x + 260, 26, 42, 46)

    x = margin
    for i, category in ipairs(categories) do
        local tw = label(category.label, x, 106, 17, i == state.tab and white or muted)
        if i == state.tab then box(x, 127, tw, 3, 1, orange) end
        target("tab", x - 8, 84, tw + 16, 46, i)
        x = x + tw + 34
    end
    title_left = x
end

local function grid(state)
    header(state)
    if #state.items == 0 then
        local text = #state.all == 0 and "Media folder unavailable or empty" or "No matches"
        label(text, width / 2, height / 2, 24, muted, nil, "center")
        return
    end
    selected_title(state.items[state.index])
    local w = state.card_width
    local h = w * 1.5
    for i = state.offset * state.columns + 1, #state.items do
        local row = math.floor((i - 1) / state.columns) - state.offset
        local y = grid_top + row * (h + 79)
        if y >= height then break end
        local x = margin + (i - 1) % state.columns * (w + gap)
        local item = state.items[i]
        cards[i] = poster(item, x, y, w, h)
        label(item.metadata, x, y + h + 45, 14, muted, w)
        caption(cards[i], i == state.index)
        target("select", x, y, w, h + 50, i)
    end
end

local function details(state)
    local show = state.show
    label("‹   Library", margin, 49, 21, orange)
    target("back", 38, 23, 130, 52)
    local pw = math.min(315, width * 0.27, (height - 220) / 1.5)
    poster(show, margin, 105, pw, pw * 1.5)
    local x = pw + 94
    local w = width - x - margin
    label(show.name, x, 123, 32, white, w)
    label(show.metadata .. "   ·   " .. #show.files .. " files", x, 165, 17, muted)
    local start = show.resume or show.files[1]
    if not start then
        label("No playable files", x, 229, 20, muted)
        return
    end
    local y = 125 + pw * 1.5
    box(margin, y, pw, 48, 7, orange)
    gfx.icon_play_pause(cr, 72, y + 24, 17, 1, bg, 1)
    local action = show.resume and "Resume" or "Play"
    label(action .. " " .. start.code, 92, y + 24, 17, bg, pw - 50)
    target("resume", margin, y, pw, 48)
    label(show.category.movie and "FILES" or "EPISODES", x, 211, 14, muted)
    label(state.index .. " / " .. #show.files, width - margin, 211, 14, muted, nil, "right")
    for i = state.offset + 1, math.min(#show.files, state.offset + state.rows) do
        local file = show.files[i]
        local top = list_top + (i - state.offset - 1) * row_height
        local selected = i == state.index
        box(x, top, w, 51, 6, selected and light or panel)
        if selected then box(x, top + 9, 3, 33, 1, orange) end
        label(file.code, x + 17, top + 25, 16, selected and orange or muted, 103)
        label(file.title, x + 130, top + 25, 17, white, w - ((file.watched or file.position) and 225 or 149))
        if file.watched then
            gfx.icon_check(cr, width - 73, top + 25, 18, orange, 1)
        elseif file.position then
            label(gfx.format_time(file.position), width - 65, top + 25, 15, orange, nil, "right")
        end
        target("select", x, top, w, 51, i)
    end
end

function M.layout(state)
    if state.show then
        state.columns = 1
        state.rows = math.max(1, math.floor((height - list_top) / row_height))
    else
        state.columns = math.max(3, math.floor((width - 70) / 203))
        state.card_width = (width - 2 * margin + gap) / state.columns - gap
        state.rows = math.max(1, math.floor((height - grid_top + 20) / (state.card_width * 1.5 + 79)))
    end
    state.count = state.show and #state.show.files or #state.items
    state.max_offset = math.max(0, math.ceil(state.count / state.columns) - state.rows)
    state.offset = math.min(state.offset, state.max_offset)
end

local function scrollbar(state)
    if state.max_offset == 0 then return end
    local x = width - margin / 2 - 3
    local top = state.show and list_top or grid_top
    local track = state.show and state.rows * row_height - 6 or height - top - 20
    local thumb = math.max(28, track * state.rows / (state.rows + state.max_offset))
    local y = top + (track - thumb) * state.offset / state.max_offset
    box(x, top, 6, track, 3, light)
    box(x, y, 6, thumb, 3, orange)
end

function M.draw(state, previous)
    if not state.show and previous and cards[previous] and cards[state.index] then
        caption(cards[previous], false)
        caption(cards[state.index], true)
        selected_title(state.items[state.index])
        commit()
        return
    end
    posters.cancel()
    targets, cards = {}, {}
    box(0, 0, width, height, 0, bg)
    if state.show then details(state) else grid(state) end
    scrollbar(state)
    box(width - 80, 29, 40, 40, 8, panel)
    label("×", width - 60, 48, 25, white, nil, "center")
    target("close", width - 80, 29, 40, 40)
    commit()
    posters.flush(paint_poster, commit)
end

function M.resize(w, h)
    if not w or not h or w <= 0 or h <= 0 then return false end
    if cr and w == canvas.w and h == canvas.h then return false end
    scale = math.min(w / 760, h / 590, math.max(1, math.min(w / 1500, h / 890)))
    width, height = w / scale, h / scale
    cr = gfx.ensure_canvas(canvas, w, h)
    cairo.cairo_scale(cr, scale, scale)
    return true
end

function M.destroy()
    posters.cancel()
    gfx.destroy_canvas(canvas)
    targets, cards, cr = nil, nil, nil
end

return M
