{
  cacert,
  clippy,
  lib,
  openssl,
  pkg-config,
  rustPlatform,
  sqlite,
  stdenv,
}:
rustPlatform.buildRustPackage {
  pname = "agent-vault";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [./Cargo.toml ./Cargo.lock ./clippy.toml ./src ./tests];
  };
  cargoHash = "sha256-VtesL6mXCzDyp+c+SvPnz2HrPv60GKN22192d1hVSIk=";

  nativeBuildInputs = [pkg-config];
  nativeCheckInputs = [clippy];
  buildInputs = [sqlite] ++ lib.optionals stdenv.hostPlatform.isLinux [openssl];

  # The SDK requires HTTPS in release builds, and the test server uses loopback HTTP.
  checkType = "debug";
  postCheck = ''
    CARGO_PROFILE_DEV_DEBUG=0 cargo clippy --offline --locked --all-targets --all-features -- --deny warnings
  '';
  env =
    {CARGO_PROFILE_TEST_DEBUG = "0";}
    // lib.optionalAttrs stdenv.hostPlatform.isLinux {
      SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    };
  __darwinAllowLocalNetworking = true;
  passthru.maintenance.source = "repository";

  meta = {
    description = "Headless access to a dedicated Bitwarden vault through Agent Access";
    license = lib.licenses.gpl3Only;
    mainProgram = "agent-vault";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
