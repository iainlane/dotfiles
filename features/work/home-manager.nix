{pkgs, ...}: {
  home.packages = with pkgs; [
    chainctl
    melange
    wolfictl

    openssl

    semgrep
    slack
    vale
  ];

  dotfiles = {
    git.signing = {
      directories."~/dev/chainguard/".ssh.key = "~/.ssh/id_ed25519";
      # Some individual work repositories require gitsign, so install
      # it alongside the default SSH signer.
      gitsign.enable = true;
    };
  };

  # Block the `/share` command so work sessions can't be uploaded to
  # opencode's public share service.
  programs.opencode.settings.share = "disabled";
}
