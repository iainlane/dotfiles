{
  hostConfig,
  lib,
  ...
}: {
  options.ssh.destination = {
    enable = lib.mkEnableOption "an SSH `Host` block for this machine on every host with `base.ssh.hosts`";

    hostName = lib.mkOption {
      type = lib.types.str;
      default = hostConfig.hostname;
      defaultText = lib.literalExpression "hostConfig.hostname";
      description = "The address that SSH connects to.";
    };

    aliases = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["os"];
      description = "Further `Host` names for this machine, as well as its record name.";
    };
  };
}
