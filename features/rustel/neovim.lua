return function(dir, paths)
	return {
		{
			name = "rustel-neovim",
			dir = dir,
			main = "rustel",
			lazy = false,
			opts = { command = paths.rustel },
		},
		{
			"neovim/nvim-lspconfig",
			opts = {
				servers = {
					rustel = {
						cmd = { paths.rustel, "lsp", "--stdio" },
						filetypes = { "rustel" },
						root_markers = { ".git" },
						mason = false,
					},
				},
			},
		},
	}
end
