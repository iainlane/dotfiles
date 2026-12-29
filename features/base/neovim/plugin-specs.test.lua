vim.opt.runtimepath:prepend(arg[1])

local specs = require("plugins.nix-plugins")
local expected = {
	{ name = "parser", dir = arg[2], lazy = false },
	{
		{ dir = arg[3], opts = { parser = arg[2], enabled = true } },
		{ "example/extra" },
	},
}

assert(vim.deep_equal(specs, expected), "Unexpected Lazy.nvim specs: " .. vim.inspect(specs))
