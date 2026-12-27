{
  upstreamPackage,
  lib,
  stdenv,
  darwin,
  coreutils,
}: let
  version = "2026.12.20";
in
  assert lib.assertMsg (lib.versionOlder upstreamPackage.version version)
  "nixpkgs now provides mise ${upstreamPackage.version}. Remove pkgs/mise.";
    upstreamPackage.overrideAttrs (finalAttrs: old: {
      inherit version;
      src = old.src.overrideAttrs {outputHash = "sha256-GHHuCTMr1FiLK69mrqIlbsCY6y7Fy4T2cRxc6pNRjp0=";};
      cargoHash = "sha256-GlegN93aNTHl3QGa6vCfT7SKuCUHuulwHzHCpSsBP1o=";

      cargoBuildNoDefaultFeatures = true;
      cargoBuildFeatures = [
        (
          if stdenv.hostPlatform.isDarwin
          then "rustls-native-roots"
          else "native-tls"
        )
        "self_update"
        "vfox/vendored-lua"
      ];

      cargoCheckNoDefaultFeatures = true;
      cargoCheckFeatures =
        finalAttrs.cargoBuildFeatures
        ++ [
          # The macOS TLS 1.3 regression test requires native-tls.
          (
            if stdenv.hostPlatform.isDarwin
            then "mise-tls/native-tls"
            else "mise-tls/rustls"
          )
        ];
      cargoTestFlags = lib.remove "--all-features" old.cargoTestFlags ++ ["--package=mise-tls"];

      preCheck =
        lib.optionalString stdenv.hostPlatform.isLinux ''
          substituteInPlace ./crates/mise-util/src/cmd/tests.rs \
            --replace-fail '"/bin/cat"' '"${lib.getExe' coreutils "cat"}"'
        ''
        + lib.optionalString stdenv.hostPlatform.isDarwin ''
          # The store removal tests reject temporary directories under /nix.
          export TMPDIR=/private/tmp
          substituteInPlace ./crates/mise-util/src/cmd.rs \
            --replace-fail '"/bin/ps"' '"${darwin.ps}/bin/ps"'
        '';

      checkFlags =
        old.checkFlags
        ++ lib.optionals stdenv.hostPlatform.isDarwin [
          # The Darwin sandbox forbids nested sandbox-exec and lacks pkgbuild.
          "--skip"
          "toolset::running::tests::refused_processes_make_the_list_incomplete"
          "--skip"
          "cmd::tests::test_deny_process_sandbox_runs_a_dynamic_program"
          "--skip"
          "file::tests::extraction::test_pkg_"
        ]
        ++ lib.optionals stdenv.hostPlatform.isLinux [
          # The Nix user namespace changes the apparent owner of parent directories.
          "--skip"
          "plugins::system_plugins::tests::"
          "--skip"
          "config::config_file::typed_consent::tests::ownership_checks_each_link_on_the_way"
          "--skip"
          "config::config_file::typed_consent::tests::ownership_checks_the_directories_a_link_leads_through"
          # The builder must support nested Landlock sandboxes.
          "--skip"
          "sandbox::landlock::tests::test_network_only_sandbox_keeps_reparenting_an_outer_sandbox_allows"
        ];

      passthru =
        old.passthru
        // {
          updateScript = null;
          tests =
            old.passthru.tests
            // {
              usageCompat = old.passthru.tests.usageCompat.overrideAttrs (test: {
                buildCommand = lib.replaceStrings ["<(mise usage)"] [''<(mise usage) -- mise ""''] test.buildCommand;
              });
            };
          maintenance = {
            source = "input";
            inputs = ["nixpkgs"];
            temporary = true;
            retirement = "Remove pkgs/mise when nixpkgs provides mise ${version} or newer.";
          };
        };
    })
