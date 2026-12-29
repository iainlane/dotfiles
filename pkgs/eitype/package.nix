# To update: nix run .#update-eitype
{
  fetchFromGitHub,
  lib,
  libxkbcommon,
  pkg-config,
  rustPlatform,
  updaters,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "eitype";
  version = "0.3.0";

  src = fetchFromGitHub {
    owner = "Adam-D-Lewis";
    repo = "eitype";
    tag = finalAttrs.version;
    hash = "sha256-FtJc183hChxipc8nP4aXtqsFFAnq31i1M6yxR4PqmiI=";
  };

  cargoHash = "sha256-9X5x7HmIH6lTpef1t3EGA18Np+ZN+lKywXXupNisuUc=";

  nativeBuildInputs = [pkg-config];
  buildInputs = [libxkbcommon];

  passthru.updateScript = updaters.mkNixUpdateUpdater {
    refresh = true;
    attr = "eitype";
  };

  meta = {
    description = "CLI tool for typing text via the emulated-input (EI) protocol on Wayland";
    homepage = "https://github.com/Adam-D-Lewis/eitype";
    license = lib.licenses.asl20;
    mainProgram = "eitype";
    platforms = lib.platforms.linux;
  };
})
