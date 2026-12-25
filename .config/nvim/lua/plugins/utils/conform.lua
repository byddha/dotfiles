return {
    "stevearc/conform.nvim",
    event = "BufWritePre",
    opts = {
        formatters_by_ft = {
            lua = { "stylua" },
            css = { "prettier" },
            html = { "prettier" },
            typescript = { "eslint" },
            python = {},
            cs = { "csharpier" },
            go = { "goimports" },
            gdscript = { "gd-fmt" },
        },

        format_on_save = {
            timeout_ms = 2000,
            lsp_format = "fallback",
        },

        formatters = {
            ["gd-fmt"] = {
                command = "gd-fmt",
                args = { "--stdin-filename", "$FILENAME", "-" },
            },
            csharpier = {
                command = "dotnet-csharpier",
                args = { "--write-stdout" },
            },
        },
    },
}
