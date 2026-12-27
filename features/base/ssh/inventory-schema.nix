{
  hostConfig,
  lib,
  ...
}: let
  algorithmList = lib.types.nullOr (lib.types.nonEmptyListOf (lib.types.strMatching "[a-zA-Z0-9][a-zA-Z0-9@._+-]*"));
in {
  options.ssh.loginKeyFiles = lib.mkOption {
    type = lib.types.listOf lib.types.path;
    default = [];
    description = "Public key files for this machine to log in to hosts with base.ssh.authorizedKeys.";
  };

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

    addresses = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [];
      description = "Additional addresses that SSH connects to as entered.";
    };

    hostKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "The public host key to trust for this destination and its additional addresses.";
    };

    algorithms = {
      keyExchange = lib.mkOption {
        type = algorithmList;
        default = ["mlkem768x25519-sha256"];
        description = "Allowed SSH key exchange algorithms in order of preference. Null uses the client's defaults.";
      };

      hostKey = lib.mkOption {
        type = algorithmList;
        default = ["ssh-mldsa44-ed25519"];
        description = "Allowed SSH host signature algorithms in order of preference. Null uses the client's defaults.";
      };
    };
  };
}
