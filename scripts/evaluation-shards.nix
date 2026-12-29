{
  targets,
  checks,
}: let
  inherit (builtins) attrNames concatStringsSep elemAt genList groupBy length listToAttrs match substring;

  hasPrefix = prefix: text: substring 0 (builtins.stringLength prefix) text == prefix;

  shardFor = target:
    if target.system != "x86_64-linux"
    then "system-${target.system}"
    else if hasPrefix "x86_64-linux-deploy-" target.cohort
    then "x86_64-linux-deploy"
    else if target.rootSuffix == "x86_64-linux/packages"
    then "x86_64-linux-packages"
    else if hasPrefix "x86_64-linux/slow-checks-podman-oci-containers-" target.rootSuffix
    then "x86_64-linux-podman-oci"
    else if hasPrefix "x86_64-linux/slow-checks-podman-podman" target.rootSuffix
    then "x86_64-linux-podman"
    else if hasPrefix "x86_64-linux/slow-checks-" target.rootSuffix
    then "x86_64-linux-other-slow"
    else "x86_64-linux-checks";

  groups = groupBy shardFor targets;
  linuxChecks = groups.x86_64-linux-checks or [];
  chunkSize = 48;
  checkShards = genList (index: let
    offset = index * chunkSize;
    remaining = length linuxChecks - offset;
  in {
    name = "x86_64-linux-checks-${toString offset}";
    value = genList (i: elemAt linuxChecks (offset + i)) (
      if remaining < chunkSize
      then remaining
      else chunkSize
    );
  }) (builtins.div (length linuxChecks + chunkSize - 1) chunkSize);

  shards = removeAttrs groups ["x86_64-linux-checks"] // listToAttrs checkShards;

  field = pattern: value:
    if match pattern value == null
    then throw "Invalid evaluation manifest field: ${value}"
    else value;

  rows = includePaths: name:
    concatStringsSep "" (map (target: let
        suffix = field "[^\t\n\r]+" target.rootSuffix;
        path = field "[^\t\n\r]+\\.drv" target.rootDrvPath;
      in
        "${name}\t${suffix}"
        + (
          if includePaths
          then "\t${path}"
          else ""
        )
        + "\n")
      shards.${name});

  planned = listToAttrs (map (target: {
      name = target.rootSuffix;
      value = true;
    })
    targets);
  remaining =
    builtins.mapAttrs (system:
      builtins.mapAttrs (name: check:
        if planned ? ${"${system}/checks-${name}"}
        then null
        else check.drvPath))
    checks;
in {
  inventory = concatStringsSep "" (map (rows false) (attrNames shards));
  shards = builtins.mapAttrs (name: _: rows true name) shards;
  remainingChecks = builtins.deepSeq remaining "All checks evaluated.\n";
}
