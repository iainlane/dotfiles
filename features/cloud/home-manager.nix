{
  pkgs,
  pkgs-unstable,
  ...
}: {
  home.packages = with pkgs; [
    (pkgs-unstable.google-cloud-sdk.withExtraComponents [
      pkgs-unstable.google-cloud-sdk.components.gke-gcloud-auth-plugin
    ])
    awscli2

    kubectl
  ];
}
