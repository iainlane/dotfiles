{
  fetchFromGitHub,
  lib,
  updaters,
  vimUtils,
}:
vimUtils.buildVimPlugin {
  pname = "rustel-neovim";
  version = "0-unstable-2026-11-18";

  src = fetchFromGitHub {
    owner = "tzfm";
    repo = "rustel-neovim";
    rev = "99e5910d9bb8583cd1f226237504677a8d195683";
    hash = "sha256-xegnXk4a+c9ZlIV8aKPNCsmMbZNp2Ydc9o6AhhPAcp0=";
  };

  nvimRequireCheck = "rustel";

  passthru.updateScript = updaters.mkNixUpdateUpdater {
    attr = "rustel-neovim";
    extraFlags = ["--version=branch=main"];
  };

  meta = {
    description = "Neovim playback and visualisations for Rustel scores";
    homepage = "https://github.com/tzfm/rustel-neovim";
    license = lib.licenses.agpl3Plus;
  };
}
