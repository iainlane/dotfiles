{
  pkgs,
  pkgs-unstable,
  ...
}: {
  home.packages = with pkgs; [
    terraform

    kubernetes-helm
    jq
    yq-go

    cosign
    crane
    dive
    docker-compose
    go-containerregistry
    grype
    oras
    podman
    podman-compose
    (
      if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
      then pkgs-unstable.qemu
      else qemu
    )
    syft

    act
    actionlint
    codeowners
    shellcheck

    stylua
    tokei
    twiggy

    tldr

    uv

    zizmor
  ];
}
