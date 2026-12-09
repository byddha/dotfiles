-- Persistent headless mpv worker for fast seekbar hover thumbnails in /dev/shm.

local mp = require("mp")
local utils = require("mp.utils")
local ffi = require("ffi")

ffi.cdef[[
struct ui_sockaddr_un {
    uint16_t sun_family;
    char sun_path[108];
};

int getpid(void);
int socket(int domain, int type, int protocol);
int connect(int sockfd, const void *addr, uint32_t addrlen);
ssize_t send(int sockfd, const void *buf, size_t len, int flags);
ssize_t recv(int sockfd, void *buf, size_t len, int flags);
int close(int fd);
]]

local AF_UNIX = 1
local SOCK_STREAM = 1
local SOCK_NONBLOCK = 2048
local MSG_DONTWAIT = 0x40
local MSG_NOSIGNAL = 0x4000

local drain_buf = ffi.new("uint8_t[4096]")

local CONFIG = {
    -- Maximum thumbnail width in pixels (height preserves display aspect ratio)
    max_width = 240,
    -- Maximum thumbnail height in pixels
    max_height = 148,
    -- Maximum decoded BGRA frames kept in memory LRU cache (~7 MB at 240x135)
    max_cache = 60,
    -- Target number of quantized seek buckets across the video duration
    target_buckets = 240,
    -- Polling interval in seconds while a frame request is actively in-flight
    poll_interval = 0.02,
    -- Timeout in seconds before abandoning a stalled thumbnail seek
    request_timeout = 1.5,
}

local PID = ffi.C.getpid()
local SOCK_PATH = string.format("/dev/shm/mpv-ui-thumb-%d.sock", PID)
local OUT_PATH = string.format("/dev/shm/mpv-ui-thumb-%d.bgra", PID)

local M = {}

local on_ready = nil
local worker_proc = nil
local sock_fd = -1
local loaded_path = nil

local thumb_w = 0
local thumb_h = 0
local frame_bytes = 0

local cache = {}
local cache_order = {}
local last_frame = nil

local inflight_bucket = nil
local inflight_since = 0
local queued_bucket = nil
local poll_timer = nil

local function is_local_video(st)
    if not st.path or st.path == "" or st.is_image or st.duration <= 0 then
        return false
    end
    if st.video_dw <= 0 or st.video_dh <= 0 then
        return false
    end
    if st.path:match("^[%a][%w%+%-%.]*://") then
        return false
    end
    return true
end

local function compute_thumb_size(dw, dh)
    local scale = math.min(CONFIG.max_width / dw, CONFIG.max_height / dh)
    local w = math.max(16, math.floor(dw * scale / 2 + 0.5) * 2)
    local h = math.max(16, math.floor(dh * scale / 2 + 0.5) * 2)
    return w, h
end

local function bucket_step(duration)
    return math.max(1, math.floor(duration / CONFIG.target_buckets))
end

local function quantize(sec, duration)
    local step = bucket_step(duration)
    return math.floor(sec / step + 0.5) * step
end

local function close_socket()
    if sock_fd >= 0 then
        ffi.C.close(sock_fd)
        sock_fd = -1
    end
end

local function drain_socket()
    if sock_fd < 0 then
        return
    end
    while true do
        local n = tonumber(ffi.C.recv(sock_fd, drain_buf, 4096, MSG_DONTWAIT))
        if n == 0 then
            close_socket()
            return
        elseif n < 0 then
            return
        end
    end
end

local function write_raw(payload)
    local written = tonumber(ffi.C.send(sock_fd, payload, #payload, MSG_NOSIGNAL))
    if written ~= #payload then
        close_socket()
        return false
    end
    return true
end

local function connect_socket()
    if sock_fd >= 0 then
        return true
    end
    local fd = ffi.C.socket(AF_UNIX, SOCK_STREAM + SOCK_NONBLOCK, 0)
    if fd < 0 then
        return false
    end
    local addr = ffi.new("struct ui_sockaddr_un")
    addr.sun_family = AF_UNIX
    ffi.copy(addr.sun_path, SOCK_PATH, math.min(#SOCK_PATH, 107))
    if ffi.C.connect(fd, addr, ffi.sizeof(addr)) ~= 0 then
        ffi.C.close(fd)
        return false
    end
    sock_fd = fd
    -- Suppress unsolicited IPC events so the reply buffer stays tiny
    write_raw('{"command":["disable_event","all"]}\n')
    return true
end

local function send_cmd(cmd)
    if not connect_socket() then
        return false
    end
    drain_socket()
    if sock_fd < 0 and not connect_socket() then
        return false
    end
    local payload = utils.format_json({ command = cmd }) .. "\n"
    return write_raw(payload)
end

local function stop_poll()
    if poll_timer then
        poll_timer:kill()
        poll_timer = nil
    end
end

local function store_frame(bucket, bytes_str)
    local buf = ffi.new("uint8_t[?]", frame_bytes)
    ffi.copy(buf, bytes_str, frame_bytes)
    local entry = { buf = buf, w = thumb_w, h = thumb_h, bucket = bucket }
    cache[bucket] = entry
    last_frame = entry

    cache_order[#cache_order + 1] = bucket
    if #cache_order > CONFIG.max_cache then
        local oldest = table.remove(cache_order, 1)
        if oldest ~= bucket then
            cache[oldest] = nil
        end
    end
    return entry
end

local function start_seek(bucket)
    os.remove(OUT_PATH)
    inflight_bucket = bucket
    inflight_since = mp.get_time()
    queued_bucket = nil

    if not send_cmd({ "seek", bucket, "absolute+keyframes" }) then
        -- Worker socket may still be coming up; poll will retry on next tick
        inflight_bucket = nil
        queued_bucket = bucket
    end
end

local function ensure_poll()
    if poll_timer then
        return
    end
    poll_timer = mp.add_periodic_timer(CONFIG.poll_interval, function()
        if not loaded_path then
            stop_poll()
            return
        end

        drain_socket()

        if inflight_bucket == nil then
            if queued_bucket ~= nil then
                if connect_socket() then
                    start_seek(queued_bucket)
                elseif mp.get_time() - inflight_since > CONFIG.request_timeout then
                    stop_poll()
                end
            else
                stop_poll()
            end
            return
        end

        local info = utils.file_info(OUT_PATH)
        if info and info.size == frame_bytes then
            local f = io.open(OUT_PATH, "rb")
            local data = f and f:read(frame_bytes) or nil
            if f then f:close() end

            if data and #data == frame_bytes then
                store_frame(inflight_bucket, data)
                inflight_bucket = nil
                if queued_bucket ~= nil and not cache[queued_bucket] then
                    start_seek(queued_bucket)
                else
                    queued_bucket = nil
                    stop_poll()
                end
                if on_ready then
                    on_ready()
                end
                return
            end
        end

        if mp.get_time() - inflight_since > CONFIG.request_timeout then
            inflight_bucket = nil
            if queued_bucket ~= nil then
                start_seek(queued_bucket)
            else
                stop_poll()
            end
        end
    end)
end

local function spawn_worker(path, w, h, initial_bucket)
    M.reset()

    thumb_w = w
    thumb_h = h
    frame_bytes = w * h * 4
    loaded_path = path
    inflight_bucket = initial_bucket
    inflight_since = mp.get_time()

    os.remove(SOCK_PATH)
    os.remove(OUT_PATH)

    local vf = string.format("scale=%d:%d:flags=fast_bilinear,format=bgra", w, h)
    local handle
    handle = mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = false,
        capture_stderr = false,
        args = {
            "mpv",
            "--no-config",
            "--load-scripts=no",
            "--osc=no",
            "--ytdl=no",
            "--load-stats-overlay=no",
            "--load-console=no",
            "--load-select=no",
            "--load-positioning=no",
            "--load-commands=no",
            "--load-context-menu=no",
            "--load-auto-profiles=no",
            "--input-default-bindings=no",
            "--idle=yes",
            "--pause=yes",
            "--keep-open=yes",
            "--really-quiet",
            "--no-terminal",
            "--audio=no",
            "--sub=no",
            "--osd-level=0",
            "--hwdec=no",
            "--vd-lavc-fast",
            "--vd-lavc-skiploopfilter=all",
            "--vd-lavc-skipframe=nonkey",
            "--hr-seek=no",
            "--sws-fast=yes",
            "--vf=" .. vf,
            "--ovc=rawvideo",
            "--ovcopts=flags=+bitexact",
            "--of=image2",
            "--ofopts=update=1",
            "--o=" .. OUT_PATH,
            "--input-ipc-server=" .. SOCK_PATH,
            "--start=" .. tostring(initial_bucket),
            "--",
            path,
        },
    }, function()
        if worker_proc == handle then
            worker_proc = nil
            close_socket()
        end
    end)
    worker_proc = handle
end

function M.set_on_ready(cb)
    on_ready = cb
end

function M.request(st, sec)
    if not is_local_video(st) then
        return nil
    end

    local w, h = compute_thumb_size(st.video_dw, st.video_dh)
    local bucket = quantize(sec, st.duration)

    if loaded_path ~= st.path or thumb_w ~= w or thumb_h ~= h then
        spawn_worker(st.path, w, h, bucket)
        ensure_poll()
        return nil
    end

    local hit = cache[bucket]
    if hit then
        last_frame = hit
        return hit
    end

    if inflight_bucket == nil then
        if sock_fd >= 0 then
            start_seek(bucket)
        else
            queued_bucket = bucket
        end
        ensure_poll()
    elseif inflight_bucket ~= bucket then
        queued_bucket = bucket
    end

    return last_frame
end

function M.reset()
    stop_poll()
    if sock_fd >= 0 then
        send_cmd({ "quit" })
        close_socket()
    end
    if worker_proc then
        mp.abort_async_command(worker_proc)
        worker_proc = nil
    end
    os.remove(SOCK_PATH)
    os.remove(OUT_PATH)

    loaded_path = nil
    thumb_w = 0
    thumb_h = 0
    frame_bytes = 0
    cache = {}
    cache_order = {}
    last_frame = nil
    inflight_bucket = nil
    queued_bucket = nil
end

return M
