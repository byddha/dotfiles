local rules = {
    {
        name           = "suppress-maximize-events",
        match          = { class = ".*" },
        suppress_event = "maximize",
    },
    {
        name = "fix-xwayland-drags",
        match = {
            class      = "^$",
            title      = "^$",
            xwayland   = true,
            float      = true,
            fullscreen = false,
            pin        = false,
        },
        no_focus = true,
    },
    {
        name       = "satty-fullscreen",
        match      = { class = "com.gabm.satty" },
        fullscreen = true,
        no_anim    = true,
    },
    {
        -- vicinae tab switching asks zen to raise itself; kept off globally so games
        -- (Deadlock at round start) cannot steal focus and drop out of fullscreen
        name              = "zen-focus-on-activate",
        match             = { class = "^(zen)$" },
        focus_on_activate = true,
    },
    {
        name   = "xdg-desktop-portal-gtk-dialog",
        match  = { class = "^(Xdg-desktop-portal-gtk)$" },
        float  = true,
        center = true,
    },
    {
        name   = "hyprland-share-picker",
        match  = { class = "^(hyprland-share-picker)$" },
        float  = true,
        center = true,
    },
    {
        -- the add-torrent dialog is titled with the torrent name; only the main window keeps "qBittorrent v…"
        name   = "qbittorrent-dialogs",
        match  = { initial_class = "^(org\\.qbittorrent\\.qBittorrent)$", initial_title = "negative:^qBittorrent v.*" },
        float  = true,
        center = true,
    },
    {
        -- Keeps the password from going into another window when the mouse moves
        name         = "polkit-agent",
        match        = { class = "^(hyprpolkitagent)$" },
        float        = true,
        center       = true,
        stay_focused = true,
        dim_around   = true,
        pin          = true,
    },
    {
        name      = "file-picker",
        match     = { class = "^(com\\.mitchellh\\.ghostty)$", initial_title = "^(Select Files:|Select Directory:|Save File:)$" },
        animation = "popin 90%",
        float     = true,
        center    = true,
        size      = { 1300, 800 },
    },
    {
        -- vicinae runs yazi.desktop in ghostty with the desktop id as its class
        name   = "yazi-floating",
        match  = { class = "^(yazi\\.desktop)$" },
        float  = true,
        center = true,
        size   = { 1300, 800 },
    },
    -- {
    --     name        = "smart-gaps-one-tiled",
    --     match       = { float = false, workspace = "w[tv1]" },
    --     border_size = 0,
    -- },
    -- {
    --     name        = "smart-gaps-one-fullscreen",
    --     match       = { float = false, workspace = "f[1]" },
    --     border_size = 0,
    -- },
    {
        name            = "zen-scrolling-width",
        match           = { initial_class = "^(zen)$" },
        scrolling_width = 1,
    },
    {
        name      = "special-chatapps",
        match     = {
            class = "^(vesktop|dev\\.vencord\\.Vesktop|chrome-web\\.whatsapp\\.com__-Default|chrome-teams\\.cloud\\.microsoft__-Default)$",
        },
        workspace = "special:chatapps silent",
    },
    {
        name             = "special-gitgud",
        match            = { class = "^(dev\\.gitgud)$" },
        workspace        = "special:gitgud silent",
        scrolling_width  = 1,
        no_initial_focus = true,
    },
    {
        name      = "special-gaming-individual",
        match     = { class = "cstrike_linux64" },
        workspace = "special:gaming silent",
    },
    {
        name      = "special-gaming-minecraft",
        match     = { class = "^(com\\.mojang\\.minecraft)$" },
        workspace = "special:gaming silent",
    },
    {
        name      = "special-gaming-gamescope",
        match     = { class = "^(gamescope).*" },
        workspace = "special:gaming silent",
    },
}

for _, rule in ipairs(rules) do
    hl.window_rule(rule)
end

-- Steam/Proton games: XWayland games use steam_app_* classes, while native Wayland
-- Proton games expose their .exe as the class and set xdg_tag = "proton-game".
local game_matches = {
    { name = "steam-app",   match = { class = "^(steam_app).*" } },
    { name = "proton-game", match = { xdg_tag = "^(proton-game)$" } },
    { name = "longshot",    match = { class = "^(dev\\.magicbean\\.Longshot)$" } },
}

for _, game in ipairs(game_matches) do
    hl.window_rule({
        name            = "game-" .. game.name,
        match           = game.match,
        workspace       = "special:gaming silent",
        fullscreen      = true,
        tag             = "+cursorlock",
        confine_pointer = true,
    })
end
