vim.loader.enable()

local cached_loadfile = loadfile
local config_prefix = vim.fn.stdpath("config") .. "/"

-- Nix gives every store file the same mtime, so vim.loader cannot detect a
-- rebuilt file at an unchanged path. Resolve config files to their store paths.
_G.loadfile = function(filename, ...)
  if filename and vim.startswith(filename, config_prefix) then
    filename = vim.uv.fs_realpath(filename) or filename
  end

  return cached_loadfile(filename, ...)
end
