local plugin = assert(arg[1], "Missing tidal.nvim package path")
vim.opt.runtimepath:prepend(plugin)
vim.cmd("filetype on")

local tidal = require("tidal")
local state = require("tidal.core.state")
local marker = require("tidal.highlighting.marker")
tidal.setup()

for _, file in ipairs({ "bootfiles/BootTidal.hs", "tidal/playstate.hs" }) do
	local path = vim.api.nvim_get_runtime_file(file, false)[1]
	assert(path == plugin .. "/" .. file, "Missing packaged runtime file: " .. file)
end

local writes = {}
local exited = false
local repl = require("tidal.repl.ghci"):new()
repl.stdin = {
	is_closing = function()
		return false
	end,
	write = function(_, text)
		writes[#writes + 1] = text
	end,
}
repl.exit = function()
	exited = true
end
require("tidal.core.boot").tidal = function()
	state.ghci = repl
end
tidal.api.start_event_highlighting = function() end

local launched = 0
vim.api.nvim_create_autocmd("User", {
	pattern = "TidalLaunch",
	callback = function()
		launched = launched + 1
	end,
})

vim.cmd.edit("test.tidal")
assert(vim.bo.filetype == "tidal", "Neovim did not detect the .tidal filetype")
vim.cmd.TidalLaunch()
assert(launched == 1 and state.launched, ":TidalLaunch did not emit the launch event")

vim.api.nvim_set_current_line('d1 $ s "bd cp"')
tidal.api.send_line()
assert(
	vim.deep_equal(writes, { 'd1 $ s (deltaContext 7 1 "bd cp")\n' }),
	"Unexpected REPL input: " .. vim.inspect(writes)
)

local buf = vim.api.nvim_get_current_buf()
local tokens = vim.tbl_map(function(mark)
	return vim.api.nvim_buf_get_text(buf, mark[2], mark[3], mark[4].end_row, mark[4].end_col, {})[1]
end, vim.api.nvim_buf_get_extmarks(buf, marker.ns, 0, -1, { details = true }))
assert(vim.deep_equal(tokens, { "bd", "cp" }), "Unexpected playback markers: " .. vim.inspect(tokens))

marker.deleteAllMarkers()
assert(#vim.api.nvim_buf_get_extmarks(buf, marker.ns, 0, -1, {}) == 0, "Playback markers survived cleanup")
vim.cmd.TidalQuit()
assert(exited and not state.launched, ":TidalQuit did not stop the REPL")
