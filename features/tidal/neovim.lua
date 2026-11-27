return function(paths)
	return {
		name = "tidal.nvim",
		dir = paths.tidalNvim,
		lazy = false,
		dependencies = {
			{
				name = "tree-sitter-haskell",
				dir = paths.haskellParser,
			},
			{
				name = "tree-sitter-haskell-queries",
				dir = paths.haskellQueries,
			},
		},
		opts = {
			boot = { tidal = { cmd = paths.ghci } },
			mappings = {
				send_line = false,
				send_visual = false,
				send_block = false,
				send_node = false,
				send_hush = { key = "<localleader>th" },
				send_silence = { key = "<localleader>ts" },
			},
		},
		config = function(_, opts)
			local tidal = require("tidal")
			local state = require("tidal.core.state")
			local transport = require("tidal.core.message").tidal
			tidal.setup(opts)

			local audio
			local pending
			local group = vim.api.nvim_create_augroup("TidalIntegration", { clear = true })

			for _, method in ipairs({ "send_line", "send_multiline" }) do
				local send = transport[method]
				transport[method] = function(text, start)
					if pending then
						local buf = vim.api.nvim_get_current_buf()
						local tick = vim.api.nvim_buf_get_changedtick(buf)
						pending[#pending + 1] = function()
							if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_changedtick(buf) == tick then
								vim.api.nvim_buf_call(buf, function()
									send(text, start)
								end)
							else
								send(text)
							end
						end
					elseif audio then
						send(text, start)
					end
				end
			end

			local function stop_audio()
				local job = audio
				audio = nil
				pending = nil
				if job and not job:is_closing() then
					job:kill("sigterm")
				end
			end

			vim.api.nvim_create_user_command("TidalQuit", function()
				if state.launched then
					tidal.api.exit_tidal()
				end
				stop_audio()
				require("tidal.highlighting.marker").deleteAllMarkers()
			end, { desc = "Quit Tidal and SuperDirt" })
			vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = stop_audio })

			vim.api.nvim_create_autocmd("User", {
				group = group,
				pattern = "TidalLaunch",
				callback = function()
					pending = {}
					local job
					local output = ""
					local listening = false
					job = vim.system(
						{ paths.superdirt },
						{
							text = true,
							stdout = function(_, data)
								if not data or listening then
									return
								end
								output = output .. data
								if output:find("SuperDirt: listening on port 57120", 1, true) then
									listening = true
									vim.schedule(function()
										if audio ~= job then
											return
										end
										local sends = pending
										pending = nil
										for _, send in ipairs(sends) do
											send()
										end
									end)
								end
							end,
						},
						vim.schedule_wrap(function(result)
							if audio == job then
								vim.cmd.TidalQuit()
								local log = vim.trim(output .. (result.stderr or "")):sub(-1500)
								vim.notify("SuperDirt exited.\n" .. log, vim.log.levels.ERROR)
							end
						end)
					)
					audio = job
					vim.defer_fn(function()
						if audio == job and pending then
							vim.cmd.TidalQuit()
							vim.notify("SuperDirt did not start within 30 seconds.", vim.log.levels.ERROR)
						end
					end, 30000)
				end,
			})

			local function evaluate(send)
				return function()
					local repl = state.ghci
					if not audio or not (repl and repl.proc and repl.proc:is_active()) then
						vim.cmd.TidalQuit()
						vim.cmd.TidalLaunch()
					end
					send()
				end
			end

			vim.api.nvim_create_autocmd("FileType", {
				group = group,
				pattern = "tidal",
				callback = function(event)
					vim.treesitter.start(event.buf)
					local function map(mode, key, action, desc)
						vim.keymap.set(mode, key, action, { buffer = event.buf, desc = desc })
					end

					map({ "n", "i" }, "<S-CR>", evaluate(tidal.api.send_line), "Evaluate Tidal line")
					map(
						"n",
						"<Plug>(TidalEvaluateSelection)",
						evaluate(tidal.api.send_visual),
						"Evaluate Tidal selection"
					)
					map("x", "<S-CR>", "<Esc><Plug>(TidalEvaluateSelection)gv", "Evaluate Tidal selection")
					map({ "n", "i", "x" }, "<M-CR>", evaluate(tidal.api.send_block), "Evaluate Tidal block")
					map("n", "<leader><CR>", evaluate(tidal.api.send_node), "Evaluate Tidal expression")
					map("n", "<localleader>tn", "<Cmd>TidalNotification<CR>", "Show Tidal REPL output")
					map("n", "<localleader>tq", "<Cmd>TidalQuit<CR>", "Quit Tidal and SuperDirt")
					require("which-key").add({ { "<localleader>t", group = "Tidal", buffer = event.buf } })
				end,
			})
		end,
	}
end
