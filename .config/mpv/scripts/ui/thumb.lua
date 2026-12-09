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
    -- Maximum decoded BGRA frames kept in memory FIFO cache (~7 MB at 240x135)
    max_cache = 60,
    -- Target number of quantized seek buckets across the video duration
    target_buckets = 240,
    -- Polling interval in seconds while a frame request is actively in-flight
    poll_interval = 0.02,
    -- Timeout in seconds before abandoning a stalled thumbnail seek
    request_timeout = 1.5,
}

local PID = ffi.C.getpid()
local worker_gen = 0
local sock_path = nil
local out_path = nil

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
    if not sock_path then
        return false
    end
    local fd = ffi.C.socket(AF_UNIX, SOCK_STREAM + SOCK_NONBLOCK, 0)
    if fd < 0 then
        return false
    end
    local addr = ffi.new("struct ui_sockaddr_un")
    addr.sun_family = AF_UNIX
    ffi.copy(addr.sun_path, sock_path, math.min(#sock_path, 107))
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
    local entry = { buf = buf, w = thumb_w, h = thumb_h }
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

local function retire_worker()
    stop_poll()
    if sock_fd >= 0 then
        send_cmd({ "quit" })
        close_socket()
    end
    if worker_proc then
        mp.abort_async_command(worker_proc)
        worker_proc = nil
    end
    if sock_path then os.remove(sock_path); sock_path = nil end
    if out_path then os.remove(out_path); out_path = nil end
    inflight_bucket = nil
    queued_bucket = nil
end

local spawn_worker

local function start_seek(bucket)
    if not out_path then
        return
    end
    os.remove(out_path)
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
        if not loaded_path or not worker_proc or not out_path then
            stop_poll()
            return
        end

        drain_socket()

        if inflight_bucket == nil then
            if queued_bucket ~= nil then
                if connect_socket() then
                    start_seek(queued_bucket)
                elseif mp.get_time() - inflight_since > CONFIG.request_timeout then
                    retire_worker()
                end
            else
                stop_poll()
            end
            return
        end

        local info = utils.file_info(out_path)
        if info and info.size == frame_bytes then
            local f = io.open(out_path, "rb")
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
            -- Retire stalled worker so a late write can never pollute a later request's bucket
            local next_b = queued_bucket
            local path, w, h = loaded_path, thumb_w, thumb_h
            retire_worker()
            if next_b ~= nil and path then
                spawn_worker(path, w, h, next_b, true)
                ensure_poll()
            end
        end
    end)
end

spawn_worker = function(path, w, h, initial_bucket, keep_cache)
    if keep_cache then
        retire_worker()
    else
        M.reset()
    end

    worker_gen = worker_gen + 1
    local my_sock = string.format("/dev/shm/mpv-ui-thumb-%d-%d.sock", PID, worker_gen)
    local my_out = string.format("/dev/shm/mpv-ui-thumb-%d-%d.bgra", PID, worker_gen)
    sock_path = my_sock
    out_path = my_out

    thumb_w = w
    thumb_h = h
    frame_bytes = w * h * 4
    loaded_path = path
    inflight_bucket = initial_bucket
    inflight_since = mp.get_time()

    os.remove(my_sock)
    os.remove(my_out)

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
            "--o=" .. my_out,
            "--input-ipc-server=" .. my_sock,
            "--start=" .. tostring(initial_bucket),
            "--",
            path,
        },
    }, function()
        os.remove(my_sock)
        os.remove(my_out)
        if worker_proc == handle then
            worker_proc = nil
            sock_path = nil
            out_path = nil
            inflight_bucket = nil
            queued_bucket = nil
            stop_poll()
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
    local same_media = (loaded_path == st.path and thumb_w == w and thumb_h == h)

    if same_media then
        local hit = cache[bucket]
        if hit then
            last_frame = hit
            return hit
        end
    end

    if not same_media or not worker_proc then
        spawn_worker(st.path, w, h, bucket, same_media)
        ensure_poll()
        return same_media and last_frame or nil
    end

    if inflight_bucket == nil then
        if sock_fd >= 0 then
            start_seek(bucket)
        else
            queued_bucket = bucket
            inflight_since = mp.get_time()
        end
        ensure_poll()
    elseif inflight_bucket ~= bucket then
        queued_bucket = bucket
    end

    return last_frame
end

function M.reset()
    retire_worker()
    loaded_path = nil
    thumb_w = 0
    thumb_h = 0
    frame_bytes = 0
    cache = {}
    cache_order = {}
    last_frame = nil
end

return M
