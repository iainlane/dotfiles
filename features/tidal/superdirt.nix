{
  lib,
  stdenv,
  pipewire,
  supercollider-with-sc3-plugins,
  tidal-cycles-full,
  writeShellApplication,
  superColliderApp ? "/Applications/SuperCollider.app",
}: let
  inherit (tidal-cycles-full) superdirt;
  sclang = "${superColliderApp}/Contents/MacOS/sclang";
  args = "-D -l ${superdirt}/sclang_conf.yaml ${./superdirt.scd}";
in
  writeShellApplication {
    name = "tidal-superdirt";
    text =
      if stdenv.hostPlatform.isDarwin
      then ''
        if [[ ! -x ${lib.escapeShellArg sclang} ]]; then
          echo 'SuperCollider is missing. Activate the system configuration to install it.' >&2
          exit 1
        fi
        exec ${lib.escapeShellArg sclang} ${args}
      ''
      else ''
        export QT_QPA_PLATFORM=offscreen
        sclang=${supercollider-with-sc3-plugins}/bin/sclang
        pipewire_socket="''${PIPEWIRE_RUNTIME_DIR:-''${XDG_RUNTIME_DIR:-/run/user/$UID}}/''${PIPEWIRE_REMOTE:-pipewire-0}"
        if [[ -S "$pipewire_socket" ]]; then
          exec ${pipewire.jack}/bin/pw-jack "$sclang" ${args}
        fi
        exec "$sclang" ${args}
      '';
  }
