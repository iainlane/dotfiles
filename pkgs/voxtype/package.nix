# To update the pinned fork: nix run .#update-voxtype
{
  lib,
  stdenv,
  rustPlatform,
  fetchFromGitHub,
  gh,
  updaters,
  versionCheckHook,
  clang,
  cmake,
  curl,
  dbus,
  bubblewrap,
  gitMinimal,
  installShellFiles,
  libclang,
  makeBinaryWrapper,
  pkg-config,
  alsa-lib,
  dotool,
  libnotify,
  oniguruma,
  openssl,
  pciutils,
  python3,
  sqlite,
  wl-clipboard,
  wtype,
  which,
  xclip,
  xdotool,
  installManPages ? stdenv.buildPlatform.canExecute stdenv.hostPlatform,
  installShellCompletions ? stdenv.buildPlatform.canExecute stdenv.hostPlatform,
  vulkanSupport ? false,
  shaderc,
  vulkan-headers,
  vulkan-loader,
  spirv-headers,
  onnxSupport ? false,
  onnxruntime,
  waylandSupport ? stdenv.hostPlatform.isLinux,
  waylandRuntimePackages ? [
    dotool
    wl-clipboard
    wtype
  ],
  x11Support ? stdenv.hostPlatform.isLinux,
  x11RuntimePackages ? [
    xclip
    xdotool
  ],
}: let
  source = lib.importJSON ./source.json;
  inherit (source) version;
  inherit (stdenv.hostPlatform) isDarwin isLinux isx86_64;
  dynamicOnnxSupport = onnxSupport && stdenv.hostPlatform.isLinux;
  ggufSupport = onnxSupport;
  rustflags = lib.optionalString (isLinux && isx86_64) "-C target-cpu=x86-64-v3";
  infoPlist = builtins.toFile "Info.plist" (
    builtins.replaceStrings ["@version@"] [version] (builtins.readFile ./Info.plist)
  );
  src = fetchFromGitHub {
    owner = "iainlane";
    repo = "voxtype";
    rev = source.revision;
    inherit (source) hash;
  };

  # Cargo.lock pins four crates from one openvino-rs Git revision, and
  # fetchCargoVendor (cargoHash) cannot copy that checkout: a submodule
  # contains a symlink loop, and fetchCargoVendor follows it until the path
  # is too long. importCargoLock fetches the repository with fetchgit, which
  # keeps the symlink as is.
  cargoDeps = rustPlatform.importCargoLock {
    lockFile = ./Cargo.lock;
    outputHashes = {
      "openvino-finder-0.11.0" = "sha256-nQWeHNdLlRk+owh3B6VpArAG2dr66HeBI2RHfDhyvvU=";
      "openvino-genai-0.11.0" = "sha256-nQWeHNdLlRk+owh3B6VpArAG2dr66HeBI2RHfDhyvvU=";
      "openvino-genai-sys-0.11.0" = "sha256-nQWeHNdLlRk+owh3B6VpArAG2dr66HeBI2RHfDhyvvU=";
      "openvino-sys-0.11.0" = "sha256-nQWeHNdLlRk+owh3B6VpArAG2dr66HeBI2RHfDhyvvU=";
    };
  };

  ggufWorker = rustPlatform.buildRustPackage {
    pname = "voxtype-gguf-worker";
    inherit version src cargoDeps;

    cargoBuildFlags = ["-p" "voxtype-gguf-worker"];
    buildFeatures =
      lib.optional isLinux "vulkan"
      ++ lib.optional isDarwin "metal";
    doCheck = false;

    nativeBuildInputs =
      [cmake gitMinimal pkg-config]
      ++ lib.optionals isLinux [shaderc vulkan-headers];
    buildInputs = lib.optionals isLinux [spirv-headers vulkan-headers vulkan-loader];

    env = {
      LIBCLANG_PATH = "${lib.getLib libclang}/lib";
      RUSTFLAGS = rustflags;
    };
    preBuild = ''
      export CMAKE_BUILD_PARALLEL_LEVEL=$NIX_BUILD_CORES
    '';
  };
in
  rustPlatform.buildRustPackage {
    pname = "voxtype";
    inherit version src cargoDeps;

    nativeCheckInputs =
      [curl python3 which]
      ++ lib.optionals isLinux [bubblewrap dbus];

    # A child forked by another test can keep the OAuth listener's port open
    # between the test's first connection and its attempt to bind again.
    dontUseCargoParallelTests = true;

    checkFlags =
      [
        "--skip=meeting::assistant::tests::codex_runs_in_a_jail_that_hides_home"
      ]
      ++ lib.optionals isDarwin [
        "--skip=setup::binary::tests::running_variant_reads_the_live_process_not_the_symlink"
      ];

    buildFeatures =
      lib.optionals stdenv.hostPlatform.isDarwin ["gpu-metal"]
      ++ lib.optionals vulkanSupport ["gpu-vulkan"]
      ++ lib.optionals ggufSupport ["gguf" "parakeet-gguf"]
      ++ lib.optionals dynamicOnnxSupport [
        "parakeet-load-dynamic"
        "moonshine"
        "sensevoice"
        "paraformer"
        "dolphin"
        "omnilingual"
      ];

    nativeBuildInputs =
      [
        clang
        cmake
        gitMinimal
        installShellFiles
        makeBinaryWrapper
        pkg-config
      ]
      ++ lib.optionals vulkanSupport [
        shaderc
        vulkan-headers
        vulkan-loader
      ];

    buildInputs =
      [openssl sqlite]
      ++ lib.optionals stdenv.hostPlatform.isLinux [alsa-lib]
      ++ lib.optionals vulkanSupport [
        vulkan-headers
        vulkan-loader
      ]
      ++ lib.optional dynamicOnnxSupport onnxruntime
      ++ lib.optional dynamicOnnxSupport oniguruma;

    env = {
      LIBCLANG_PATH = "${lib.getLib libclang}/lib";
      RUSTFLAGS = rustflags;
    };

    preBuild =
      ''
        export CMAKE_BUILD_PARALLEL_LEVEL=$NIX_BUILD_CORES
      ''
      + lib.optionalString vulkanSupport ''
        export VULKAN_SDK="${shaderc.bin}"
      ''
      + lib.optionalString dynamicOnnxSupport ''
        export ORT_LIB_LOCATION="${lib.getLib onnxruntime}/lib"
      '';

    postInstall =
      ''
        install -Dm644 config/default.toml \
          "$out/share/voxtype/default-config.toml"
      ''
      + lib.optionalString ggufSupport ''
        ln -s ${ggufWorker}/bin/voxtype-gguf-worker "$out/bin/voxtype-gguf-worker"
      ''
      + lib.optionalString stdenv.hostPlatform.isLinux ''
        install -Dm644 packaging/io.voxtype.Voxtype.desktop \
          "$out/share/applications/io.voxtype.Voxtype.desktop"

        wrapProgram "$out/bin/voxtype" ${
          lib.escapeShellArgs (
            [
              "--prefix"
              "PATH"
              ":"
              (lib.makeBinPath (
                [
                  libnotify
                  which
                ]
                ++ lib.optionals vulkanSupport [pciutils]
                ++ lib.optionals waylandSupport waylandRuntimePackages
                ++ lib.optionals x11Support x11RuntimePackages
              ))
            ]
            ++ lib.optionals dynamicOnnxSupport [
              "--set"
              "ORT_DYLIB_PATH"
              "${lib.getLib onnxruntime}/lib/libonnxruntime.so"
              "--prefix"
              "LD_LIBRARY_PATH"
              ":"
              "${lib.getLib onnxruntime}/lib"
            ]
          )
        }
      ''
      + lib.optionalString stdenv.hostPlatform.isDarwin ''
        app="$out/Applications/Voxtype.app/Contents"
        install -Dm755 "$out/bin/voxtype" "$app/MacOS/voxtype-bin"
        install -Dm644 ${infoPlist} "$app/Info.plist"
        install -Dm644 assets/icon.png "$app/Resources/AppIcon.png"

        ${lib.optionalString ggufSupport ''
          install -Dm755 ${ggufWorker}/bin/voxtype-gguf-worker "$app/MacOS/voxtype-gguf-worker"
        ''}
      ''
      + lib.optionalString installManPages ''
        installManPage target/${stdenv.hostPlatform.rust.rustcTarget}/release/build/voxtype-*/out/man/*
      ''
      + lib.optionalString installShellCompletions ''
        installShellCompletion packaging/completions/voxtype.{bash,zsh,fish}
      '';

    nativeInstallCheckInputs = [versionCheckHook];
    doInstallCheck = true;

    passthru.updateScript = updaters.mkScriptUpdater {
      pname = "voxtype";
      script = ./update.bash;
      extraRuntimeInputs = [gh];
    };

    meta = {
      description = "Voice-to-text with push-to-talk";
      longDescription = ''
        Voxtype is a push-to-talk voice-to-text daemon for Linux and macOS.
        Hold a hotkey while speaking, then release it to transcribe and type
        the text at the cursor position.
      '';
      homepage = "https://voxtype.io";
      downloadPage = "https://voxtype.io/download/";
      changelog = "https://github.com/peteonrails/voxtype/releases/tag/v${version}";
      license = lib.licenses.mit;
      maintainers = with lib.maintainers; [DuskyElf];
      platforms = lib.platforms.linux ++ ["aarch64-darwin"];
      mainProgram = "voxtype";
    };
  }
