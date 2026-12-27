{
  lib,
  destinations,
}: {
  config,
  pkgs,
  ...
}: let
  enabled = lib.filterAttrs (_: destination: destination.enable) destinations;

  entries = lib.concatLists (lib.mapAttrsToList (name: destination: let
      inherit (destination) hostName algorithms hostKeyFile;
      addresses = lib.concatStringsSep "," ([hostName] ++ destination.addresses);
      knownHosts = pkgs.writeText "ssh-known-hosts" "${addresses} ${lib.fileContents hostKeyFile}\n";
      trust = lib.optionalAttrs (hostKeyFile != null) {
        GlobalKnownHostsFile = toString knownHosts;
        StrictHostKeyChecking = "yes";
      };
      routedNames = lib.unique ([name hostName] ++ destination.aliases);
    in
      map (alias: {
        name = alias;
        inherit hostName algorithms trust;
      })
      routedNames
      ++ map (address: {
        name = address;
        hostName = address;
        inherit algorithms trust;
      })
      destination.addresses)
    enabled);

  names = map (entry: lib.toLower entry.name) entries;
  duplicates = lib.unique (lib.filter (name: lib.count (other: other == name) names > 1) names);
in {
  assertions = [
    {
      assertion = duplicates == [];
      message = "These SSH destination names are used by more than one host: ${lib.concatStringsSep ", " duplicates}";
    }
  ];

  programs.ssh.settings = lib.listToAttrs (map (entry: let
      inherit (entry.algorithms) keyExchange hostKey;
    in
      lib.nameValuePair entry.name ({
          HostName = entry.hostName;
          User = config.home.username;
        }
        // entry.trust
        // lib.optionalAttrs (keyExchange != null) {KexAlgorithms = lib.concatStringsSep "," keyExchange;}
        // lib.optionalAttrs (hostKey != null) {HostKeyAlgorithms = lib.concatStringsSep "," hostKey;}))
    entries);
}
