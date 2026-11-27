local spec = dofile(arg[1])({ rustelNvim = arg[2], rustel = arg[3] })
local player = spec[1]
vim.opt.runtimepath:prepend(player.dir)
vim.cmd("filetype plugin on")
vim.cmd("runtime plugin/rustel.lua")
player.opts.args = { "--output", "silent", "--no-save-session" }
require(player.main).setup(player.opts)

vim.lsp.config("rustel", spec[2].opts.servers.rustel)
vim.lsp.enable("rustel")

vim.cmd.edit("test.strudel")
local buf = vim.api.nvim_get_current_buf()
assert(vim.bo.filetype == "rustel", "The .strudel buffer did not get the Rustel filetype")
assert(vim.fn.exists(":RustelStart") == 2, "The Rustel playback command is missing")
assert(vim.fn.maparg("<C-CR>", "i", false, true).buffer == 1, "The Rustel playback mapping is missing")

vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "$: note(" })
assert(
	vim.wait(5000, function()
		return #vim.diagnostic.get(buf, { severity = vim.diagnostic.severity.ERROR }) > 0
	end),
	"Rustel did not report invalid code"
)

vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "$: no" })
local client = assert(vim.lsp.get_clients({ name = "rustel", bufnr = buf })[1], "The Rustel LSP did not attach")
local response = client:request_sync("textDocument/completion", {
	textDocument = vim.lsp.util.make_text_document_params(buf),
	position = { line = 0, character = 5 },
}, 5000, buf)
local completions = assert(response and response.result, "Rustel did not return completions")
assert(
	vim.iter(completions.items or completions):any(function(item)
		return item.label == "note"
	end),
	"Rustel did not complete the note function"
)

vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '$: note("c e g").s("sine")' })
vim.cmd.RustelStart()
local activeNotes = vim.api.nvim_get_namespaces()["rustel-active"]
assert(
	vim.wait(5000, function()
		return #vim.api.nvim_buf_get_extmarks(buf, activeNotes, 0, -1, {}) > 0
	end),
	"Rustel did not highlight any playing notes"
)
vim.cmd("RustelStop!")
