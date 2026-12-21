local home = assert(os.getenv("HOME"), "HOME is not set")
local anchor = dofile(home .. "/.config/rex/pickers/anchor.lua")

local dir = assert(rex.args.dir, "missing dir")
assert(type(dir) == "string" and #dir > 0, "invalid dir")
local cwd = assert(rex.args.cwd, "missing cwd")
assert(type(cwd) == "string" and #cwd > 0, "invalid cwd")
local label = assert(rex.args.label, "missing label")
assert(type(label) == "string" and #label > 0, "invalid label")

local want_rows = tonumber(rex.args.rows)
assert(want_rows and want_rows >= 3 and want_rows <= 60, "invalid rows: " .. tostring(rex.args.rows))
local want_cols = tonumber(rex.args.cols)
assert(want_cols and want_cols >= 20 and want_cols <= 300, "invalid cols: " .. tostring(rex.args.cols))
local row_offset = tonumber(rex.args.row_offset)
assert(row_offset and row_offset >= -5 and row_offset <= 5, "invalid row_offset: " .. tostring(rex.args.row_offset))

local server = os.getenv("REX_SERVER")
assert(not server or server:sub(1, 7) == "unix://", "local unix REX_SERVER required")

local expected_block = assert(os.getenv("REX_BLOCK"), "REX_BLOCK is not set")
local session_id = assert(rex.session_id, "rex.session_id is nil")
local block_id = assert(rex.block_id, "rex.block_id is nil")
assert(block_id == expected_block, "block_id mismatch: " .. block_id .. " != " .. expected_block)

local af = assert(io.open(dir .. "/argv", "rb"), "missing argv file")
local raw_argv = assert(af:read("*a"), "failed reading argv file")
af:close()

local fzf_args = {}
local i = 1
local alen = #raw_argv
while i <= alen do
    local z = assert(raw_argv:find("\0", i, true), "unterminated argv entry")
    fzf_args[#fzf_args + 1] = raw_argv:sub(i, z - 1)
    i = z + 1
end
assert(#fzf_args > 0, "empty fzf argv")

local in_path = dir .. "/in"
local out_path = dir .. "/out"
local rc_path = dir .. "/rc"

local target = anchor.measure_target(session_id, block_id, want_rows, want_cols, row_offset)

local cmd = {
    "/bin/sh",
    "-c",
    'in=$1 out=$2 rc=$3; shift 3; printf "\\033[6 q"; FZF_DEFAULT_OPTS= FZF_DEFAULT_OPTS_FILE= fzf "$@" < "$in" > "$out"; printf "%d" "$?" > "$rc"',
    "_",
    in_path,
    out_path,
    rc_path,
}
for _, arg in ipairs(fzf_args) do
    cmd[#cmd + 1] = arg
end

local layer, le = rex.call("session.new_layer", {
    session_id = session_id,
    window_id = target.window_id,
    bounds = target.bounds,
    focus = true,
    layout = {
        block = {
            label = label,
            flavor = "com.superlogical.terminal.shell",
            options = {
                shell = "none",
                cwd = cwd,
                size = target.size,
                command = cmd,
            },
        },
    },
})
assert(layer and layer.layer_id and layer.block_ids and layer.block_ids[1], "session.new_layer failed: " .. tostring(le))
local worker_block = layer.block_ids[1]

rex.wait("block_closed", {block_id = worker_block})

local rcf = io.open(rc_path, "rb")
if not rcf then
    return 130
end
local rc_raw = assert(rcf:read("*a"), "failed reading rc file")
rcf:close()
local rc = tonumber(rc_raw)
assert(rc ~= nil, "non-numeric fzf exit code: " .. string.format("%q", rc_raw))
return rc
