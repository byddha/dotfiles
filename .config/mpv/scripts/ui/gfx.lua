-- Thin Cairo + Pango + mpv overlay-add FFI rendering engine (Linux x86_64).

local mp = require("mp")
local ffi = require("ffi")

local cairo = ffi.load("libcairo.so.2")
local pango = ffi.load("libpango-1.0.so.0")
local pangocairo = ffi.load("libpangocairo-1.0.so.0")
local gobject = ffi.load("libgobject-2.0.so.0")
local fontconfig = ffi.load("libfontconfig.so.1")

ffi.cdef[[
typedef struct _cairo_surface cairo_surface_t;
typedef struct _cairo cairo_t;
typedef struct _PangoLayout PangoLayout;
typedef struct _PangoFontDescription PangoFontDescription;
typedef struct _PangoAttrList PangoAttrList;
typedef struct _PangoAttribute PangoAttribute;

typedef enum {
    CAIRO_FORMAT_ARGB32 = 0
} cairo_format_t;

typedef enum {
    CAIRO_OPERATOR_CLEAR = 0,
    CAIRO_OPERATOR_SOURCE = 1,
    CAIRO_OPERATOR_OVER = 2
} cairo_operator_t;

typedef enum {
    CAIRO_LINE_CAP_BUTT = 0,
    CAIRO_LINE_CAP_ROUND = 1,
    CAIRO_LINE_CAP_SQUARE = 2
} cairo_line_cap_t;

typedef enum {
    CAIRO_LINE_JOIN_MITER = 0,
    CAIRO_LINE_JOIN_ROUND = 1,
    CAIRO_LINE_JOIN_BEVEL = 2
} cairo_line_join_t;

typedef enum {
    PANGO_ELLIPSIZE_NONE = 0,
    PANGO_ELLIPSIZE_START = 1,
    PANGO_ELLIPSIZE_MIDDLE = 2,
    PANGO_ELLIPSIZE_END = 3
} PangoEllipsizeMode;

cairo_surface_t *cairo_image_surface_create(cairo_format_t format, int width, int height);
cairo_surface_t *cairo_image_surface_create_for_data(
    unsigned char *data, cairo_format_t format, int width, int height, int stride);
unsigned char *cairo_image_surface_get_data(cairo_surface_t *surface);
int cairo_image_surface_get_stride(cairo_surface_t *surface);
void cairo_surface_flush(cairo_surface_t *surface);
void cairo_surface_destroy(cairo_surface_t *surface);

cairo_t *cairo_create(cairo_surface_t *target);
void cairo_destroy(cairo_t *cr);
void cairo_save(cairo_t *cr);
void cairo_restore(cairo_t *cr);
void cairo_set_operator(cairo_t *cr, cairo_operator_t op);
void cairo_set_source_rgba(cairo_t *cr, double red, double green, double blue, double alpha);
void cairo_set_source_surface(cairo_t *cr, cairo_surface_t *surface, double x, double y);
void cairo_paint(cairo_t *cr);
void cairo_paint_with_alpha(cairo_t *cr, double alpha);
void cairo_translate(cairo_t *cr, double tx, double ty);
void cairo_scale(cairo_t *cr, double sx, double sy);

void cairo_new_path(cairo_t *cr);
void cairo_close_path(cairo_t *cr);
void cairo_move_to(cairo_t *cr, double x, double y);
void cairo_line_to(cairo_t *cr, double x, double y);
void cairo_arc(cairo_t *cr, double xc, double yc, double radius, double angle1, double angle2);
void cairo_rectangle(cairo_t *cr, double x, double y, double width, double height);
void cairo_fill(cairo_t *cr);
void cairo_fill_preserve(cairo_t *cr);
void cairo_stroke(cairo_t *cr);
void cairo_clip(cairo_t *cr);
void cairo_set_line_width(cairo_t *cr, double width);
void cairo_set_line_cap(cairo_t *cr, cairo_line_cap_t line_cap);
void cairo_set_line_join(cairo_t *cr, cairo_line_join_t line_join);

PangoLayout *pango_cairo_create_layout(cairo_t *cr);
PangoFontDescription *pango_font_description_from_string(const char *str);
void pango_font_description_free(PangoFontDescription *desc);
void pango_layout_set_font_description(PangoLayout *layout, const PangoFontDescription *desc);
void pango_layout_set_text(PangoLayout *layout, const char *text, int length);
void pango_layout_set_width(PangoLayout *layout, int width);
void pango_layout_set_alignment(PangoLayout *layout, int alignment);
void pango_layout_set_wrap(PangoLayout *layout, int wrap);
void pango_layout_set_ellipsize(PangoLayout *layout, PangoEllipsizeMode ellipsize);
void pango_layout_get_pixel_size(PangoLayout *layout, int *width, int *height);
void pango_cairo_show_layout(cairo_t *cr, PangoLayout *layout);
PangoAttrList *pango_attr_list_new(void);
PangoAttribute *pango_attr_font_features_new(const char *features);
void pango_attr_list_insert(PangoAttrList *list, PangoAttribute *attr);
void pango_layout_set_attributes(PangoLayout *layout, PangoAttrList *attrs);
void pango_attr_list_unref(PangoAttrList *list);
void g_object_unref(void *object);
int FcConfigAppFontAddDir(void *config, const unsigned char *dir);

int snprintf(char *str, size_t size, const char *format, ...);
]]

local PANGO_SCALE = 1024
local PI = math.pi

local fonts_dir = mp.command_native({"expand-path", "~~/fonts"})
if fonts_dir and fonts_dir:sub(1, 1) == "/" then
    fontconfig.FcConfigAppFontAddDir(nil, fonts_dir)
end

local M = {
    cairo = cairo,
    PI = PI,
}

-- Shared scratch resources for text measurement, font cache & tabular numerals
local scratch_surface = cairo.cairo_image_surface_create(cairo.CAIRO_FORMAT_ARGB32, 1, 1)
local scratch_cr = cairo.cairo_create(scratch_surface)
local size_w = ffi.new("int[1]")
local size_h = ffi.new("int[1]")
local font_cache = {}

local tnum_attrs = pango.pango_attr_list_new()
pango.pango_attr_list_insert(tnum_attrs, pango.pango_attr_font_features_new("tnum=1"))

local function get_font_desc(font_str)
    local desc = font_cache[font_str]
    if not desc then
        desc = pango.pango_font_description_from_string(font_str)
        font_cache[font_str] = desc
    end
    return desc
end

-- =========================================================================
-- Math & Formatting Utilities
-- =========================================================================

function M.clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function M.lerp(a, b, t)
    return a + (b - a) * t
end

function M.in_rect(x, y, r)
    return r ~= nil and x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h
end

function M.format_num(v)
    return (string.format("%.2f", v):gsub("%.?0+$", ""))
end

function M.format_time(sec)
    if not sec or sec ~= sec then
        return "0:00"
    end
    local neg = sec < 0
    sec = math.floor(math.abs(sec))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    local str = h > 0 and string.format("%d:%02d:%02d", h, m, s) or string.format("%d:%02d", m, s)
    return neg and ("-" .. str) or str
end

function M.set_color(cr, c, alpha_mul)
    local a = (c[4] or 1.0) * (alpha_mul or 1.0)
    cairo.cairo_set_source_rgba(cr, c[1], c[2], c[3], a)
end

-- =========================================================================
-- Zero-Copy mpv overlay-add Canvas Manager
-- =========================================================================

function M.create_canvas(overlay_id)
    return {
        id = overlay_id,
        w = 0,
        h = 0,
        stride = 0,
        surface = nil,
        cr = nil,
        ptr_str = nil,
        shown = false,
        ptr_buf = ffi.new("char[64]"),
    }
end

function M.ensure_canvas(c, w, h)
    w = math.max(1, math.floor(w + 0.5))
    h = math.max(1, math.floor(h + 0.5))
    if c.surface and c.w == w and c.h == h then
        cairo.cairo_save(c.cr)
        cairo.cairo_set_operator(c.cr, cairo.CAIRO_OPERATOR_CLEAR)
        cairo.cairo_paint(c.cr)
        cairo.cairo_restore(c.cr)
        return c.cr
    end

    if c.cr then cairo.cairo_destroy(c.cr) end
    if c.surface then cairo.cairo_surface_destroy(c.surface) end

    c.surface = cairo.cairo_image_surface_create(cairo.CAIRO_FORMAT_ARGB32, w, h)
    c.cr = cairo.cairo_create(c.surface)
    c.w = w
    c.h = h
    c.stride = cairo.cairo_image_surface_get_stride(c.surface)
    local ptr = cairo.cairo_image_surface_get_data(c.surface)
    ffi.C.snprintf(c.ptr_buf, 64, "&%llu", ffi.cast("unsigned long long", ffi.cast("uintptr_t", ptr)))
    c.ptr_str = ffi.string(c.ptr_buf)
    return c.cr
end

function M.commit_canvas(c, x, y)
    cairo.cairo_surface_flush(c.surface)
    mp.command_native({
        name = "overlay-add",
        id = c.id,
        x = math.floor(x + 0.5),
        y = math.floor(y + 0.5),
        file = c.ptr_str,
        offset = 0,
        fmt = "bgra",
        w = c.w,
        h = c.h,
        stride = c.stride,
    })
    c.shown = true
end

function M.hide_canvas(c)
    if c.shown then
        mp.command_native({ name = "overlay-remove", id = c.id })
        c.shown = false
    end
end

function M.destroy_canvas(c)
    M.hide_canvas(c)
    if c.cr then cairo.cairo_destroy(c.cr); c.cr = nil end
    if c.surface then cairo.cairo_surface_destroy(c.surface); c.surface = nil end
end

-- =========================================================================
-- Geometry, Images & Typography
-- =========================================================================

function M.rounded_rect(cr, x, y, w, h, r)
    r = math.min(r, w * 0.5, h * 0.5)
    cairo.cairo_new_path(cr)
    cairo.cairo_arc(cr, x + w - r, y + r, r, -PI * 0.5, 0)
    cairo.cairo_arc(cr, x + w - r, y + h - r, r, 0, PI * 0.5)
    cairo.cairo_arc(cr, x + r, y + h - r, r, PI * 0.5, PI)
    cairo.cairo_arc(cr, x + r, y + r, r, PI, PI * 1.5)
    cairo.cairo_close_path(cr)
end

function M.draw_bgra_image(cr, buf, img_w, img_h, dx, dy, dw, dh, radius, alpha)
    local surf = cairo.cairo_image_surface_create_for_data(
        buf, cairo.CAIRO_FORMAT_ARGB32, img_w, img_h, img_w * 4
    )
    cairo.cairo_save(cr)
    if radius and radius > 0 then
        M.rounded_rect(cr, dx, dy, dw, dh, radius)
        cairo.cairo_clip(cr)
    end
    cairo.cairo_translate(cr, dx, dy)
    cairo.cairo_scale(cr, dw / img_w, dh / img_h)
    cairo.cairo_set_source_surface(cr, surf, 0, 0)
    if alpha and alpha < 0.999 then
        cairo.cairo_paint_with_alpha(cr, alpha)
    else
        cairo.cairo_paint(cr)
    end
    cairo.cairo_restore(cr)
    cairo.cairo_surface_destroy(surf)
end

local function text_layout(cr, text, font_str, max_w, tabular, wrap)
    local layout = pangocairo.pango_cairo_create_layout(cr)
    pango.pango_layout_set_font_description(layout, get_font_desc(font_str))
    if tabular then pango.pango_layout_set_attributes(layout, tnum_attrs) end
    pango.pango_layout_set_text(layout, text or "", -1)
    if max_w and max_w > 0 then
        pango.pango_layout_set_width(layout, math.floor(max_w * PANGO_SCALE))
        if wrap then
            pango.pango_layout_set_wrap(layout, 2) -- PANGO_WRAP_WORD_CHAR
        else
            pango.pango_layout_set_ellipsize(layout, pango.PANGO_ELLIPSIZE_END)
        end
    end
    pango.pango_layout_get_pixel_size(layout, size_w, size_h)
    return layout, size_w[0], size_h[0]
end

function M.measure_text(text, font_str, max_w, tabular)
    local layout, w, h = text_layout(scratch_cr, text, font_str, max_w, tabular)
    gobject.g_object_unref(layout)
    return w, h
end

-- Keep the entire title visible within a fixed-height, right-aligned area.
function M.draw_title(cr, text, right, y, font_str, color, width, height)
    local layout, _, h = text_layout(cr, text, font_str, width, false, true)
    pango.pango_layout_set_alignment(layout, 2) -- PANGO_ALIGN_RIGHT
    local scale = math.min(1, height / math.max(h, 1))
    cairo.cairo_save(cr)
    cairo.cairo_translate(cr, right, y)
    cairo.cairo_scale(cr, scale, scale)
    M.set_color(cr, color)
    cairo.cairo_move_to(cr, -width, -h * 0.5)
    pangocairo.pango_cairo_show_layout(cr, layout)
    cairo.cairo_restore(cr)
    gobject.g_object_unref(layout)
end

function M.draw_text(cr, text, x, y, font_str, color, alpha, max_w, align, tabular)
    local layout, tw, th = text_layout(cr, text, font_str, max_w, tabular)

    local dx = x
    if align == "center" then
        dx = x - tw * 0.5
    elseif align == "right" then
        dx = x - tw
    end

    M.set_color(cr, color, alpha)
    cairo.cairo_move_to(cr, dx, y - th * 0.5)
    pangocairo.pango_cairo_show_layout(cr, layout)
    gobject.g_object_unref(layout)
    return tw, th
end

-- =========================================================================
-- Procedural Vector Icons (theme-color agnostic)
-- =========================================================================

-- Smooth vector morph: morph = 0.0 (pause bars) -> 1.0 (play triangle)
function M.icon_play_pause(cr, cx, cy, s, morph, color, alpha)
    local t = M.clamp(morph or 0, 0, 1)
    M.set_color(cr, color, alpha)
    local ox = cx + t * s * 0.06
    local h = s * 0.45

    -- Left bar -> left trapezoid half of play triangle
    local lx0 = ox - s * 0.36
    local lx1 = M.lerp(ox - s * 0.10, ox + s * 0.06, t)
    local ly1 = M.lerp(h, h * 0.50, t)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, lx0, cy - h)
    cairo.cairo_line_to(cr, lx1, cy - ly1)
    cairo.cairo_line_to(cr, lx1, cy + ly1)
    cairo.cairo_line_to(cr, lx0, cy + h)
    cairo.cairo_close_path(cr)
    cairo.cairo_fill(cr)

    -- Right bar -> right nose half of play triangle (tiny overlap near t=1 avoids seam)
    local rx0 = M.lerp(ox + s * 0.10, ox + s * 0.04, t)
    local rx1 = M.lerp(ox + s * 0.36, ox + s * 0.48, t)
    local ry0 = M.lerp(h, h * 0.51, t)
    local ry1 = M.lerp(h, 0.0, t)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, rx0, cy - ry0)
    cairo.cairo_line_to(cr, rx1, cy - ry1)
    cairo.cairo_line_to(cr, rx1, cy + ry1)
    cairo.cairo_line_to(cr, rx0, cy + ry0)
    cairo.cairo_close_path(cr)
    cairo.cairo_fill(cr)
end

function M.icon_volume(cr, cx, cy, s, vol, muted, color, mute_color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, cx - s * 0.45, cy - s * 0.18)
    cairo.cairo_line_to(cr, cx - s * 0.20, cy - s * 0.18)
    cairo.cairo_line_to(cr, cx + s * 0.08, cy - s * 0.44)
    cairo.cairo_line_to(cr, cx + s * 0.08, cy + s * 0.44)
    cairo.cairo_line_to(cr, cx - s * 0.20, cy + s * 0.18)
    cairo.cairo_line_to(cr, cx - s * 0.45, cy + s * 0.18)
    cairo.cairo_close_path(cr)
    cairo.cairo_fill(cr)

    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_set_line_width(cr, s * 0.11)
    if muted or vol <= 0 then
        M.set_color(cr, mute_color, alpha)
        cairo.cairo_new_path(cr)
        cairo.cairo_move_to(cr, cx + s * 0.22, cy - s * 0.20)
        cairo.cairo_line_to(cr, cx + s * 0.52, cy + s * 0.20)
        cairo.cairo_move_to(cr, cx + s * 0.52, cy - s * 0.20)
        cairo.cairo_line_to(cr, cx + s * 0.22, cy + s * 0.20)
        cairo.cairo_stroke(cr)
    else
        cairo.cairo_new_path(cr)
        cairo.cairo_arc(cr, cx + s * 0.08, cy, s * 0.28, -PI * 0.32, PI * 0.32)
        cairo.cairo_stroke(cr)
        if vol >= 50 then
            cairo.cairo_new_path(cr)
            cairo.cairo_arc(cr, cx + s * 0.08, cy, s * 0.46, -PI * 0.34, PI * 0.34)
            cairo.cairo_stroke(cr)
        end
    end
end

function M.icon_headphones(cr, cx, cy, s, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.13)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_new_path(cr)
    cairo.cairo_arc(cr, cx, cy + s * 0.04, s * 0.38, PI, 2 * PI)
    cairo.cairo_stroke(cr)
    M.rounded_rect(cr, cx - s * 0.44, cy + s * 0.02, s * 0.18, s * 0.34, s * 0.07)
    cairo.cairo_fill(cr)
    M.rounded_rect(cr, cx + s * 0.26, cy + s * 0.02, s * 0.18, s * 0.34, s * 0.07)
    cairo.cairo_fill(cr)
end

function M.icon_captions(cr, cx, cy, s, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.11)
    M.rounded_rect(cr, cx - s * 0.46, cy - s * 0.34, s * 0.92, s * 0.68, s * 0.12)
    cairo.cairo_stroke(cr)
    -- Two subtle subtitle lines inside frame
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, cx - s * 0.28, cy + s * 0.02)
    cairo.cairo_line_to(cr, cx + s * 0.06, cy + s * 0.02)
    cairo.cairo_move_to(cr, cx + s * 0.16, cy + s * 0.02)
    cairo.cairo_line_to(cr, cx + s * 0.28, cy + s * 0.02)
    cairo.cairo_move_to(cr, cx - s * 0.28, cy + s * 0.17)
    cairo.cairo_line_to(cr, cx + s * 0.28, cy + s * 0.17)
    cairo.cairo_stroke(cr)
end

function M.icon_undo_redo(cr, cx, cy, s, dir, color, alpha)
    -- dir = -1 for undo (counter-clockwise left arrow), +1 for redo (clockwise right arrow)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.13)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_set_line_join(cr, cairo.CAIRO_LINE_JOIN_ROUND)

    local r = s * 0.34
    local acy = cy + s * 0.08
    cairo.cairo_new_path(cr)
    if dir < 0 then
        cairo.cairo_arc(cr, cx + s * 0.04, acy, r, -PI * 0.85, PI * 0.35)
    else
        cairo.cairo_arc(cr, cx - s * 0.04, acy, r, PI * 0.65, PI * 1.85)
    end
    cairo.cairo_stroke(cr)

    -- Arrowhead at the top-left (undo) or top-right (redo) tip of the arc
    local tip_x = (dir < 0) and (cx + s * 0.04 - r * 0.89) or (cx - s * 0.04 + r * 0.89)
    local tip_y = acy - r * 0.45
    local head = s * 0.24
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, tip_x, tip_y - head)
    cairo.cairo_line_to(cr, tip_x, tip_y)
    cairo.cairo_line_to(cr, tip_x - dir * head, tip_y)
    cairo.cairo_stroke(cr)
end

function M.icon_info(cr, cx, cy, s, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.12)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_new_path(cr)
    cairo.cairo_arc(cr, cx, cy, s * 0.44, 0, 2 * PI)
    cairo.cairo_stroke(cr)
    -- Dot of "i"
    cairo.cairo_new_path(cr)
    cairo.cairo_arc(cr, cx, cy - s * 0.19, s * 0.068, 0, 2 * PI)
    cairo.cairo_fill(cr)
    -- Stem of "i"
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, cx, cy - s * 0.02)
    cairo.cairo_line_to(cr, cx, cy + s * 0.24)
    cairo.cairo_stroke(cr)
end

function M.icon_more(cr, cx, cy, s, color, alpha)
    M.set_color(cr, color, alpha)
    local r = s * 0.11
    local gap = s * 0.34
    for i = -1, 1 do
        cairo.cairo_new_path(cr)
        cairo.cairo_arc(cr, cx + i * gap, cy, r, 0, 2 * PI)
        cairo.cairo_fill(cr)
    end
end

function M.icon_fullscreen(cr, cx, cy, s, is_fs, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.12)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_set_line_join(cr, cairo.CAIRO_LINE_JOIN_ROUND)
    local a, b = s * 0.40, s * 0.15
    local corners = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }
    for _, corner in ipairs(corners) do
        local sx, sy = corner[1], corner[2]
        cairo.cairo_new_path(cr)
        if not is_fs then
            cairo.cairo_move_to(cr, cx + sx * b, cy + sy * a)
            cairo.cairo_line_to(cr, cx + sx * a, cy + sy * a)
            cairo.cairo_line_to(cr, cx + sx * a, cy + sy * b)
        else
            cairo.cairo_move_to(cr, cx + sx * a, cy + sy * b)
            cairo.cairo_line_to(cr, cx + sx * b, cy + sy * b)
            cairo.cairo_line_to(cr, cx + sx * b, cy + sy * a)
        end
        cairo.cairo_stroke(cr)
    end
end

function M.icon_check(cr, cx, cy, s, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.16)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_set_line_join(cr, cairo.CAIRO_LINE_JOIN_ROUND)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, cx - s * 0.36, cy + s * 0.02)
    cairo.cairo_line_to(cr, cx - s * 0.10, cy + s * 0.28)
    cairo.cairo_line_to(cr, cx + s * 0.38, cy - s * 0.26)
    cairo.cairo_stroke(cr)
end

function M.icon_chevron(cr, cx, cy, s, dir, color, alpha)
    M.set_color(cr, color, alpha)
    cairo.cairo_set_line_width(cr, s * 0.15)
    cairo.cairo_set_line_cap(cr, cairo.CAIRO_LINE_CAP_ROUND)
    cairo.cairo_set_line_join(cr, cairo.CAIRO_LINE_JOIN_ROUND)
    cairo.cairo_new_path(cr)
    cairo.cairo_move_to(cr, cx - dir * s * 0.16, cy - s * 0.32)
    cairo.cairo_line_to(cr, cx + dir * s * 0.18, cy)
    cairo.cairo_line_to(cr, cx - dir * s * 0.16, cy + s * 0.32)
    cairo.cairo_stroke(cr)
end

function M.cleanup()
    for k, desc in pairs(font_cache) do
        pango.pango_font_description_free(desc)
        font_cache[k] = nil
    end
    if tnum_attrs then pango.pango_attr_list_unref(tnum_attrs); tnum_attrs = nil end
    if scratch_cr then cairo.cairo_destroy(scratch_cr); scratch_cr = nil end
    if scratch_surface then cairo.cairo_surface_destroy(scratch_surface); scratch_surface = nil end
end

return M
