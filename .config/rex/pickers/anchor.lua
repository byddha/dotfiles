local M = {}

M.PAD_COLS = 1.8
M.TOP_EXTRA = 1.9
M.BOTTOM_EXTRA = 0.4
M.PAD_ROWS = M.TOP_EXTRA + M.BOTTOM_EXTRA

function M.parse_cup(tail)
    local esc = string.char(27)
    local row, col
    for r, c in tail:gmatch(esc .. "%[(%d*);?(%d*)H") do
        row = (#r > 0) and tonumber(r) or 1
        col = (#c > 0) and tonumber(c) or 1
    end
    assert(row and col and row >= 1 and col >= 1, "missing CUP cursor sequence in tail=" .. string.format("%q", tail))
    return row, col
end

function M.find_block(view, target)
    local windows = assert(view.windows, "session.view returned no windows")
    assert(#windows > 0, "session.view returned empty windows")
    for _, win in ipairs(windows) do
        local wid = assert(win.window_id, "window missing window_id")
        if target == win.zoomed_block_id or target == win.tiled_zoomed_block_id then
            return wid, {0, 0, 1, 1}, nil
        end
        for _, layer in ipairs(assert(win.layers, "window missing layers")) do
            local stack = {assert(layer.layout, "layer missing layout")}
            while #stack > 0 do
                local node = table.remove(stack)
                if node.block_id == target then
                    local rect = assert(node.rect, "block node missing rect")
                    assert(#rect == 4, "malformed rect")
                    local rx, ry, rw, rh = rect[1], rect[2], rect[3], rect[4]
                    assert(rx >= 0 and rx < 1 and ry >= 0 and ry < 1 and rw > 0 and rw <= 1 and rh > 0 and rh <= 1, "out-of-range rect")
                    if layer.kind == "floating" then
                        local b = assert(layer.bounds, "floating layer missing bounds")
                        return wid, {b[1] + rx * b[3], b[2] + ry * b[4], rw * b[3], rh * b[4]}, node.label
                    end
                    return wid, {rx, ry, rw, rh}, node.label
                end
                if node.split then
                    stack[#stack + 1] = node.split.before
                    stack[#stack + 1] = node.split.after
                end
            end
        end
    end
    error("block not found in session.view: " .. target)
end

local function round4(x)
    return math.floor(x * 10000 + 0.5) / 10000
end

function M.anchor_bounds(rect, rows, cols, row, col, want_rows, want_cols, row_offset)
    local rx, ry, rw, rh = rect[1], rect[2], rect[3], rect[4]
    local cw = rw / (cols + M.PAD_COLS)
    local ch = rh / (rows + M.PAD_ROWS)

    local width = math.min(0.96, math.max(0.30, want_cols * cw))
    local height = math.min(0.75, math.max(0.16, (want_rows + 3.2) * ch))

    local eff_row = math.max(1, math.min(rows, row + row_offset))
    local cursor_x = rx + (col - 1) * cw
    local cursor_top = ry + (M.TOP_EXTRA + eff_row - 1) * ch
    local cursor_bottom = ry + (M.TOP_EXTRA + eff_row) * ch

    local margin = 0.008
    local gap = 0.25 * ch
    local left = math.min(math.max(margin, cursor_x - 2.0 * cw), 1.0 - margin - width)

    local below_y = cursor_bottom + gap
    local space_below = (1.0 - margin) - below_y
    local above_edge = cursor_top - gap
    local space_above = above_edge - margin

    local top, h
    if space_below >= height or space_below >= space_above then
        h = math.min(height, space_below)
        top = below_y
    else
        h = math.min(height, space_above)
        top = above_edge - h
    end

    local bx, by, bw, bh = round4(left), round4(top), round4(width), round4(h)
    assert(bx >= 0 and bx < 1 and by >= 0 and by < 1, "bounds origin out of range")
    assert(bw >= 0.10 and bw <= 1 and bh >= 0.10 and bh <= 1, "bounds size out of range")
    assert(bx + bw <= 1 and by + bh <= 1, "bounds overflow window")
    return {bx, by, bw, bh}
end

function M.measure_target(session_id, block_id, want_rows, want_cols, row_offset)
    local view, ve = rex.call("session.view", {session_id = session_id})
    assert(view, "session.view failed: " .. tostring(ve))
    local sz, sze = rex.call("com.superlogical.terminal.size", {session_id = session_id, block_id = block_id, args = {}})
    assert(sz, "terminal.size failed: " .. tostring(sze))
    local fm, fme = rex.call("com.superlogical.terminal.format", {
        session_id = session_id,
        block_id = block_id,
        args = {format = "vt", extra_cursor = true},
    })
    assert(fm and fm.content, "terminal.format failed: " .. tostring(fme))

    local cols, rows = sz.columns, sz.rows
    assert(cols and cols > 0 and rows and rows > 0, "invalid terminal grid")
    assert(sz.cell_width_px and sz.cell_width_px > 0 and sz.cell_height_px and sz.cell_height_px > 0, "invalid cell size")

    local tail = #fm.content > 128 and fm.content:sub(-128) or fm.content
    local row, col = M.parse_cup(tail)
    assert(row >= 1 and row <= rows and col >= 1 and col <= cols, "cursor outside terminal grid")

    local window_id, rect, label = M.find_block(view, block_id)
    local bounds = M.anchor_bounds(rect, rows, cols, row, col, want_rows, want_cols, row_offset)

    local init_cols = math.max(20, math.floor(bounds[3] / (rect[3] / (cols + M.PAD_COLS)) - M.PAD_COLS))
    local init_rows = math.max(5, math.floor(bounds[4] / (rect[4] / (rows + M.PAD_ROWS)) - M.PAD_ROWS))

    return {
        window_id = window_id,
        bounds = bounds,
        label = label,
        size = {
            columns = init_cols,
            rows = init_rows,
            cell_width_px = sz.cell_width_px,
            cell_height_px = sz.cell_height_px,
        },
    }
end

return M
