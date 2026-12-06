{
  runCommand,
  dwarfs,
  fetchurl,
  musl,
  patchelf,
}: image: let
  # tfs reads LimniFS (.tfs) images. It is pinned to the tebako version
  # that pressed the current release (source.json pressed_by); a release
  # pressed by a newer tebako needs this pin bumped to match.
  tfsVersion = "2.8.90";
  tfs = fetchurl {
    url = "https://github.com/tamatebako/tebako/releases/download/v${tfsVersion}/tfs-${tfsVersion}-linux-musl-arm64";
    sha256 = "e764bf49b7d1db158e28a537c30018bfcd643bef5a9d8e8335e17c85b2d1aaf2";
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
      # run on any Linux builder. The glob stays arch-robust: the loader is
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
