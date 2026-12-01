{username, ...}: {
  users.groups.ssh = {};
  users.users.${username} = {
    extraGroups = ["ssh"];
    openssh.authorizedKeys.keys = import ./authorized-keys.nix;
  };

  services.openssh = {
    enable = true;
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
    extraConfig = "AllowGroups ssh";
  };
}
