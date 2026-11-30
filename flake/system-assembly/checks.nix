# Checks how the consumers of a system in `dotfiles.systems` map to its
# instances, using fixture hosts shaped like evaluated host records.
{
  lib,
  featureResolver,
}: let
  systemInstances = import ../../lib/system-instances.nix {inherit lib featureResolver;};

  consumer = {
    name = "consumer";
    includes = [];
  };

  host = name: arch: channel: {
    inherit name arch channel;
    os = "generic-linux";
    system = "${arch}-linux";
    features = [consumer];
    excludes = [];
    featureNames = ["consumer"];
  };

  hosts = {
    first = host "first" "x86_64" "unstable";
    second = host "second" "x86_64" "unstable";
    third = host "third" "aarch64" "stable";
    other = host "other" "x86_64" "unstable" // {featureNames = [];};
  };

  guest = {
    usedBy = consumer;
    parameters = {};
    parametersFor = hostRecord: {
      system = "${hostRecord.arch}-linux";
      inherit (hostRecord) channel;
    };
  };

  named =
    guest
    // {
      parameters.hostname = lib.mkOption {type = lib.types.str;};
      parametersFor = hostRecord: guest.parametersFor hostRecord // {hostname = hostRecord.name;};
    };

  unused =
    guest
    // {
      usedBy = {
        name = "absent";
        includes = [];
      };
    };

  onlyAarch64 = guest // {usedBy = featureResolver.isAarch64;};

  linux = channel: {
    system = "x86_64-linux";
    inherit channel;
  };

  arm = {
    system = "aarch64-linux";
    channel = "stable";
  };

  fails = expr: !(builtins.tryEval (builtins.deepSeq expr true)).success;

  assertions = [
    {
      name = "consumers with equal parameters share one instance";
      pass = lib.attrValues (systemInstances.instancesOf guest hosts) == [arm (linux "unstable")];
    }
    {
      name = "a parameter of the system's own keeps consumers apart";
      pass = lib.length (lib.attrNames (systemInstances.instancesOf named hosts)) == 3;
    }
    {
      name = "a system without consumers has no instances";
      pass = systemInstances.instancesOf unused hosts == {};
    }
    {
      name = "a predicate selects the consumers";
      pass = lib.attrValues (systemInstances.instancesOf onlyAarch64 hosts) == [arm];
    }
    {
      name = "each consumer gets the instance for its own parameters";
      pass =
        systemInstances.keysFor {inherit guest unused;} hosts
        == {
          first.guest = systemInstances.instanceKey (linux "unstable");
          second.guest = systemInstances.instanceKey (linux "unstable");
          third.guest = systemInstances.instanceKey arm;
          other = {};
        };
    }
    {
      name = "parameters are checked against the system's options";
      pass =
        fails (systemInstances.evalParameters named (linux "unstable"))
        && fails (systemInstances.evalParameters guest (linux "testing"))
        && fails (systemInstances.evalParameters guest (linux "unstable" // {hostname = "extra";}));
    }
  ];

  failures = lib.filter (assertion: !assertion.pass) assertions;
  report = lib.concatMapStringsSep "\n" (assertion: "  ✗ ${assertion.name}") failures;
in
  {pkgs, ...}: {
    system-instances =
      pkgs.runCommandLocal "system-instances" {inherit report;}
      (
        if failures == []
        then "touch $out"
        else ''
          echo "system instance checks failed:" >&2
          printf '%s\n' "$report" >&2
          exit 1
        ''
      );
  }
