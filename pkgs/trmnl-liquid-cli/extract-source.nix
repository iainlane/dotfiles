{
  runCommand,
  dwarfs,
  fetchurl,
  musl,
  patchelf,
  stdenv,
}: image: let
  inherit (stdenv.hostPlatform) system;

  # tfs reads LimniFS (.tfs) images. It is pinned to the tebako version
  # that pressed the current release (source.json pressed_by); a release
  # pressed by a newer tebako needs this pin bumped to match.
  tfsVersion = "2.8.90";
  # Nix system → tfs release asset (file and hash from the release
  # SHA256SUMS). The tfs binary is per-architecture: patchelf only swaps
  # the dynamic loader, it cannot run an aarch64 binary on an x86_64
  # builder (or vice versa), so fetch the asset matching the builder.
  tfsAssets = {
    "x86_64-linux" = {
      file = "tfs-${tfsVersion}-linux-musl-x86_64";
      sha256 = "3869f7f4a3fb44a4f89926d2c748b40c77e58598e041f3e7cc6737ad0c90afa8";
    };
    "aarch64-linux" = {
      file = "tfs-${tfsVersion}-linux-musl-arm64";
      sha256 = "e764bf49b7d1db158e28a537c30018bfcd643bef5a9d8e8335e17c85b2d1aaf2";
    };
  };
  tfsAsset =
    tfsAssets.${system}
    or (throw "trmnl-liquid-cli: unsupported system ${system}");
  tfs = fetchurl {
    url = "https://github.com/tamatebako/tebako/releases/download/v${tfsVersion}/${tfsAsset.file}";
    inherit (tfsAsset) sha256;
  };
in
  runCommand "trmnl-liquid-cli-released-source" {
    nativeBuildInputs = [
      dwarfs
      patchelf
    ];
  } ''
    mkdir unpacked
    magic="$(head -c 4 ${image})"
    if [ "$magic" = LMFS ]; then
      cp ${tfs} ./tfs
      # patchelf rewrites the file, so it must be writable as well as
      # executable: a copy of a read-only store file is not.
      chmod u+w+x ./tfs
      # The musl build needs only its loader, so one patchelf call makes it
      # run on a builder of the same architecture (the binary is fetched
      # per-arch above). The glob stays arch-robust: the loader is
      # ld-musl-<arch>.so.1 from the musl package for the builder's system.
      interpreter="$(echo ${musl}/lib/ld-musl-*.so.1)"
      test -f "$interpreter"
      ${patchelf}/bin/patchelf --set-interpreter "$interpreter" ./tfs
      ./tfs extract ${image} -d unpacked
    else
      dwarfsextract -i ${image} -o unpacked
    fi
    mkdir -p "$out/library" "$out/locales"
    cp unpacked/local/{trmnl-liquid-cli.rb,Gemfile,Gemfile.lock} "$out/"
    if [ -d unpacked/local/locales ]; then
      cp -r unpacked/local/locales/. "$out/locales/"
    fi
    version=$(sed -n 's/^    trmnl-liquid (\([^)]*\))$/\1/p' "$out/Gemfile.lock")
    test -n "$version"
    set -- unpacked/lib/ruby/gems/*/gems/"trmnl-liquid-$version"
    test "$#" = 1
    cp -r "$1/". "$out/library/"
  ''
