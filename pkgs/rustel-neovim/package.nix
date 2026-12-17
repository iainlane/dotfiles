{
  fetchFromGitHub,
  lib,
  updaters,
  vimUtils,
}:
vimUtils.buildVimPlugin {
  pname = "rustel-neovim";
  version = "0-unstable-2026-12-13";

  src = fetchFromGitHub {
    owner = "tzfm";
    repo = "rustel-neovim";
    rev = "08416d5674d6048c9d330135abc0800a15102f75";
    hash = "sha256-9Rwu7xHPwmNZvPVpcvCUcDN9qpUQZtrezw6KrPs7GAo=";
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
