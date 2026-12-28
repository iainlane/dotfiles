{
  lib,
  testers,
  runCommandLocal,
}: let
  plan = import ./integration-plan.nix {inherit lib;};

  render = stage: args: lib.concatMapStringsSep "\n" stage (plan args);
  python = {
    name,
    script,
  }: ''
    with subtest("${name}"):
    ${lib.concatMapStringsSep "\n" (line:
      if line == ""
      then ""
      else "    " + line) (lib.splitString "\n" script)}
  '';
  shell = {
    name,
    script,
  }: ''
    echo ${lib.escapeShellArg name}
    ${script}
  '';
in {
  vm = {
    name,
    node,
    scenario,
    previous ? null,
  }:
    testers.runNixOSTest {
      inherit name;
      nodes.machine = {lib, ...}: {
        imports = [node];
        networking.useDHCP = false;
        virtualisation = {
          vlans = lib.mkForce [];
          qemu.networkingOptions = lib.mkForce ["-nic none"];
        };
      };
      testScript = {nodes, ...}:
        ''
          machine.start()
          machine.wait_for_unit("multi-user.target")
        ''
        + render python {
          inherit previous;
          candidate =
            if builtins.isFunction scenario
            then scenario nodes.machine
            else scenario;
        };
    };

  sandbox = {
    name,
    env ? {},
    scenario,
    previous ? null,
  }:
    runCommandLocal name env (render shell {
        inherit previous;
        candidate = scenario;
      }
      + ''
        touch "$out"
      '');
}
