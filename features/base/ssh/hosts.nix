# A `Host` block for each machine whose inventory enables
# `ssh.destination`, under its record name and each of its aliases.
{
  lib,
  hostInventories,
}: let
  destinations = lib.filterAttrs (_: inventory: inventory.ssh.destination.enable) hostInventories;

  entries = lib.concatLists (lib.mapAttrsToList (name: inventory:
      map (alias: {
        name = alias;
        inherit (inventory.ssh.destination) hostName;
      }) ([name] ++ inventory.ssh.destination.aliases))
    destinations);

  names = map (entry: entry.name) entries;
  duplicates = lib.unique (lib.filter (name: lib.count (other: other == name) names > 1) names);
in
  {config, ...}: {
    assertions = [
      {
        assertion = duplicates == [];
        message = "These SSH destination names are used by more than one host: ${lib.concatStringsSep ", " duplicates}";
      }
    ];

    programs.ssh.settings = lib.listToAttrs (map (entry:
        lib.nameValuePair entry.name {
          HostName = entry.hostName;
          User = config.home.username;
        })
      entries);
  }
