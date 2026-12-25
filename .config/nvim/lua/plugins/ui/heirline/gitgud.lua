local shared = require "plugins.ui.heirline.shared"

local M = {}

local SEP = " | "
local hints = {}

-- gitgud may not even be installed here: nothing is required before it has
-- announced a workspace itself
local function update()
    local api = package.loaded["gitgud.api"]
    hints = {}
    local tab = vim.api.nvim_get_current_tabpage()
    for _, workspace in ipairs(api and api.workspaces() or {}) do
        if workspace.tabpage == tab then
            hints = api.hints(workspace.id)
        end
    end
    vim.cmd "redrawstatus"
end

local group = vim.api.nvim_create_augroup("HeirlineGitGud", { clear = true })

vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "GitGudChanged",
    callback = function()
        require "gitgud.api"
        update()
    end,
})

vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = vim.schedule_wrap(function()
        if package.loaded["gitgud.api"] then
            update()
        end
    end),
})

-- whole hints only, the most relevant first; nil when not even one fits
local function fit(room)
    local text
    for i, hint in ipairs(hints) do
        local longer = (text and text .. SEP or "") .. hint.label .. ": " .. hint.lhs
        local rest = i < #hints and vim.api.nvim_strwidth(SEP .. "…") or 0
        if vim.api.nvim_strwidth(longer) + rest > room then
            return text and text .. SEP .. "…"
        end
        text = longer
    end
    return text
end

-- `reserved` is how many cells the rest of the bar needs
function M.component(reserved)
    local function text()
        return fit(vim.o.columns - reserved)
    end
    return {
        condition = function()
            return text() ~= nil
        end,
        provider = function()
            return shared.literal(text())
        end,
        hl = { fg = "cyan" },
    }
end

return M
