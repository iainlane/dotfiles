dofile(arg[1])

local config = vim.fn.stdpath("config")
local module = config .. "/lua/example.lua"

local function deploy(source)
	vim.uv.fs_unlink(config)
	assert(vim.uv.fs_symlink(source, config))
	package.loaded.example = nil

	local stat = assert(vim.uv.fs_stat(module))

	return {
		stat = { size = stat.size, mtime = stat.mtime },
		loadfile = assert(loadfile(module))(),
		require = require("example"),
	}
end

local old = deploy(arg[2])
local new = deploy(arg[3])

assert(vim.deep_equal(old.stat, new.stat), "The two versions must have the same size and mtime")

local expected = { stat = old.stat, loadfile = "new", require = "new" }
assert(vim.deep_equal(new, expected), "Neovim loaded a stale module: " .. vim.inspect(new))
