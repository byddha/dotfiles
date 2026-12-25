return {
    dir = "/mnt/data/Dev/gitgud.nvim",
    cmd = { "GitGud", "GitGudRecent", "GitGudSwitch", "GitGudClose" },
    keys = {
        { "<C-g>", "<cmd>GitGudSwitch<cr>", desc = "Switch between code and gitgud" },
        { "<C-S-g>", "<cmd>GitGudRecent<cr>", desc = "Choose a repository in gitgud" },
    },
    init = function()
        if not vim.g.gitgud_special then
            return
        end
        for _, command in ipairs { "qa", "qall", "wqa", "wqall", "xa", "xall" } do
            vim.keymap.set("ca", command, function()
                local typed = vim.fn.getcmdtype() == ":" and vim.fn.getcmdline() == command and vim.v.char ~= "!"
                return typed and "lua vim.notify('gitgud stays open, :cq exits')" or command
            end, { expr = true })
        end
    end,
}
