# Before each build, check that the local Ollama server has loaded the
# embedding model, and that it runs on the GPU when the host requires
# acceleration.
{
  config,
  lib,
  pkgs,
  ...
}: let
  common = import ../../common.nix {inherit lib;};
  probe = lib.escapeShellArgs ([
      "${pkgs.python3}/bin/python3"
      "${./check.py}"
      "--endpoint"
      (lib.removeSuffix "/v1" common.embeddings.backends.local.endpoint)
      "--model"
      common.embeddings.defaultModel.name
      "--dimension"
      (toString common.embeddings.defaultModel.dimension)
    ]
    ++ lib.optional config.dotfiles.inference.ollama.requireAcceleration "--require-acceleration");
in {
  systemd.user.services.agentsview-embed = {
    Unit = {
      After = ["ollama-model-loader.service"];
      Requires = ["ollama-model-loader.service"];
    };

    Service.ExecStartPre = probe;
  };
}
