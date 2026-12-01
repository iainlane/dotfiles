# The real sensor package comes from the private secrets repository. Against
# the secrets stub, the module installs this fake, which has the same layout
# and implements the parts of `falcond` and `falconctl` that the module and
# its NixOS test use.
{
  coreutils,
  runCommand,
  util-linux,
  writeShellScript,
}: let
  # The kernel truncates a process name to 15 bytes, so this process appears
  # as `falcon-sensor-b`, like the real sensor.
  sensor = writeShellScript "falcon-sensor-bpf" ''
    while true; do
      ${coreutils}/bin/sleep 60
    done
  '';

  daemon = writeShellScript "falcond" ''
    ${util-linux}/bin/setsid /opt/CrowdStrike/falcon-sensor-bpf < /dev/null > /dev/null 2>&1 &
    echo "$!" > /run/falcond.pid
  '';

  control = writeShellScript "falconctl" ''
    if [ "''${1-}" != -g ]; then
      exit 0
    fi
    shift

    for option in "$@"; do
      case "$option" in
        --cid) echo 'cid="00000000000000000000000000000000".' ;;
        --rfm-state) echo "rfm-state=false." ;;
        --rfm-reason) echo "rfm-reason=None, code=0x0." ;;
        --version) echo "version = 0.0.0-stub" ;;
      esac
    done
  '';
in
  runCommand "falcon-sensor-stub" {} ''
    mkdir -p "$out/opt/CrowdStrike"
    cp ${sensor} "$out/opt/CrowdStrike/falcon-sensor-bpf"
    cp ${daemon} "$out/opt/CrowdStrike/falcond"
    cp ${control} "$out/opt/CrowdStrike/falconctl"
  ''
