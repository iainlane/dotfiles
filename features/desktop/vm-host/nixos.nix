{
  lib,
  pkgs,
  pkgs-unstable,
  username,
  ...
}: {
  virtualisation.libvirtd = {
    enable = true;
    qemu = {
      swtpm.enable = true;
      package = lib.mkIf (pkgs.stdenv.hostPlatform.system == "x86_64-linux") pkgs-unstable.qemu;
    };
  };

  programs.virt-manager.enable = true;

  users.users.${username}.extraGroups = ["libvirtd"];
}
