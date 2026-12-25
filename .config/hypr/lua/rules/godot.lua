-- Prepare static rules before map. In 0.57.2 window.open_early already has a workspace.
local editor = "org.godotengine.Editor"
local cache, enabled = {}, {}

local function exact(value)
    return "^" .. value:gsub("([\\.^$|?*+(){}%[%]])", "\\%1") .. "$"
end

local function rule(class, workspace)
    local key = class .. "\0" .. (workspace or "")
    if not cache[key] then
        local match = { initial_class = exact(class) }
        -- A new main editor starts with "Godot". Leave manual launches alone.
        if class == editor then match.initial_title = "negative:^Godot$" end
        cache[key] = hl.window_rule({
            enabled = false,
            match = match,
            workspace = workspace and (workspace .. " silent") or nil,
            no_initial_focus = true,
            suppress_event = "maximize activate activatefocus",
        })
    end
    return cache[key]
end

local function update(closing)
    local active = hl.get_active_window()
    local targets, wanted = {}, {}
    local function remember(class, workspace)
        -- Shared app IDs cannot distinguish projects on different workspaces.
        if targets[class] == nil then targets[class] = workspace
        elseif targets[class] ~= workspace then targets[class] = false end
    end

    for _, w in ipairs(hl.get_windows()) do
        if w.class == editor and w.mapped and w.workspace and w.stable_id ~= closing
            and w.initial_title == "Godot" then
            local workspace = w.workspace.addressable_name
            remember(editor, workspace)
            -- Godot 4.8 uses application/config/name as the game's Wayland app ID.
            local project = w.title:match("^.- %- (.+) %- Godot Engine$")
            if project then remember(project, workspace) end
        end
    end

    if not active or targets[active.class] == nil then
        for class, workspace in pairs(targets) do
            wanted[rule(class, workspace)] = true
        end
    end
    for r in pairs(enabled) do
        if not wanted[r] then r:set_enabled(false) end
    end
    for r in pairs(wanted) do
        if not enabled[r] then r:set_enabled(true) end
    end
    enabled = wanted
end

hl.on("window.active", function() update() end)
for _, event in ipairs({ "window.open", "window.title", "window.move_to_workspace", "window.close" }) do
    hl.on(event, function(w)
        if w and w.class == editor then
            update(event == "window.close" and w.stable_id or nil)
        end
    end)
end
update()
