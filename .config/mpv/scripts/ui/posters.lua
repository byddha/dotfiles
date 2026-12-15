-- Load cached thumbnails in the current frame. Only new PNGs need a decode queue.
local mp = require("mp")
local utils = require("mp.utils")
local ffi = require("ffi")
local cairo = require("gfx").cairo
local glib = ffi.load("libglib-2.0.so.0")

ffi.cdef[[
cairo_surface_t *cairo_image_surface_create_from_png(const char *filename);
int cairo_image_surface_get_width(cairo_surface_t *surface);
int cairo_image_surface_get_height(cairo_surface_t *surface);
void cairo_surface_mark_dirty(cairo_surface_t *surface);
int g_mkdir_with_parents(const char *pathname, int mode);
int g_file_set_contents(const char *filename, const void *contents, long length, void *error);
]]

local M = {}
local WIDTH, HEIGHT = 320, 480
local BYTES = WIDTH * HEIGHT * 4
local LIMIT = 48 -- ~28 MiB across library openings
local directory = mp.command_native({"expand-path", "~~cache/library/"})
local images, order, queue = {}, {}, {}
local timer, disk

local function release(i)
    local id = table.remove(order, i)
    cairo.cairo_surface_destroy(images[id])
    images[id] = nil
end

local function remember(id, image)
    if #order == LIMIT then release(1) end
    images[id] = image
    order[#order + 1] = id
end

local function filename(id)
    return "poster-" .. id .. ".bgra"
end

-- Never prune from a partial inventory (e.g. storage disconnected).
function M.sync(items, complete)
    disk = directory:sub(1, 1) == "/" and glib.g_mkdir_with_parents(directory, 448) == 0 -- 0700
    if not complete then return end
    local live = {}
    for _, item in ipairs(items) do
        if item.poster_id then live[item.poster_id] = true end
    end
    for i = #order, 1, -1 do
        if not live[order[i]] then release(i) end
    end
    if not disk then return end
    for _, name in ipairs(utils.readdir(directory, "files") or {}) do
        local id = name:match("^poster%-(%x+)%.bgra$")
        if id and #id == 32 and not live[id] then os.remove(directory .. name) end
    end
end

local function surface()
    local image = cairo.cairo_image_surface_create(cairo.CAIRO_FORMAT_ARGB32, WIDTH, HEIGHT)
    if cairo.cairo_image_surface_get_data(image) ~= nil then return image end
    cairo.cairo_surface_destroy(image)
end

local function read(id)
    if not disk then return end
    local file = io.open(directory .. filename(id), "rb")
    if not file then return end
    local data = file:read(BYTES + 1)
    file:close()
    if not data or #data ~= BYTES then return end
    local image = surface()
    if not image then return end
    ffi.copy(cairo.cairo_image_surface_get_data(image), data, BYTES)
    cairo.cairo_surface_mark_dirty(image)
    remember(id, image)
    return image
end

local function decode(item)
    local src = cairo.cairo_image_surface_create_from_png(item.poster)
    local w = cairo.cairo_image_surface_get_width(src)
    local h = cairo.cairo_image_surface_get_height(src)
    local image = w > 0 and h > 0 and surface()
    if not image then
        cairo.cairo_surface_destroy(src)
        item.poster_id = nil
        return
    end
    local cr = cairo.cairo_create(image)
    cairo.cairo_scale(cr, WIDTH / w, HEIGHT / h)
    cairo.cairo_set_source_surface(cr, src, 0, 0)
    cairo.cairo_paint(cr)
    cairo.cairo_destroy(cr)
    cairo.cairo_surface_destroy(src)
    remember(item.poster_id, image)
    if disk then
        cairo.cairo_surface_flush(image)
        local pixels = cairo.cairo_image_surface_get_data(image)
        -- GLib writes atomically so concurrent players never see a partial file.
        glib.g_file_set_contents(directory .. filename(item.poster_id), pixels, BYTES, nil)
    end
end

function M.cancel()
    if timer then timer:kill(); timer = nil end
    queue = {}
end

function M.clear()
    M.cancel()
    for i = #order, 1, -1 do release(i) end
end

-- The caller clips the destination and restores the Cairo context.
function M.paint(cr, card)
    local id = card.item.poster_id
    if not id then return end
    local image = images[id] or read(id)
    if not image then
        queue[#queue + 1] = card
        return
    end
    cairo.cairo_translate(cr, card.x, card.y)
    cairo.cairo_scale(cr, card.w / WIDTH, card.h / HEIGHT)
    cairo.cairo_set_source_surface(cr, image, 0, 0)
    cairo.cairo_paint(cr)
end

function M.flush(paint, commit)
    if #queue == 0 then return end
    -- Yield between batches for input, but present all new posters together.
    local function batch()
        local deadline = mp.get_time() + 0.015
        repeat
            local card = table.remove(queue, 1)
            decode(card.item)
            paint(card)
        until #queue == 0 or mp.get_time() >= deadline
        if #queue > 0 then
            timer = mp.add_timeout(0.003, batch)
        else
            timer = nil
            commit()
        end
    end
    timer = mp.add_timeout(0.003, batch)
end

return M
