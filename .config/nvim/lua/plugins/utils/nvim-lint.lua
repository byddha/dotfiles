return {
    "mfussenegger/nvim-lint",
    ft = "gdscript",
    config = function()
        local lint = require "lint"
        local parse = require("lint.parser").from_pattern(
            "^.-:(%d+):(%d+): (.+) %(([%w-]+)%)$",
            { "lnum", "col", "message", "code" },
            {},
            { source = "gd-lint", severity = vim.diagnostic.severity.WARN }
        )
        lint.linters["gd-lint"] = {
            name = "gd-lint",
            cmd = "gd-lint",
            stream = "both",
            ignore_exitcode = true,
            parser = function(output, buf, cwd)
                local diagnostics = parse(output, buf, cwd)
                assert(tonumber(output:match "1 files, (%d+) issues") == #diagnostics, "Invalid gd-lint result")
                return diagnostics
            end,
        }
        vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
            group = vim.api.nvim_create_augroup("GdLint", {}),
            pattern = "*.gd",
            callback = function()
                lint.try_lint "gd-lint"
            end,
        })
    end,
}
