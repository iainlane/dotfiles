{
  pkgs,
  pkgs-stable,
  pkgs-unstable,
}: {
  inherit
    (pkgs)
    alejandra
    bacon
    deadnix
    delve
    gofumpt
    golangci-lint
    markdown-toc
    markdownlint-cli2
    oxfmt
    prettier
    regal
    shellcheck
    shfmt
    statix
    stylua
    tflint
    vale
    zizmor
    ;

  inherit (pkgs-unstable) ansible-lint;
  inherit (pkgs-stable) hadolint;
  inherit (pkgs.rubyPackages) htmlbeautifier;

  codelldb = pkgs.vscode-extensions.vadimcn.vscode-lldb;
  goimports = pkgs.gotools;
  js-debug-adapter = pkgs.vscode-js-debug;
}
