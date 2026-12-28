{lib}: {
  candidate,
  previous ? null,
}: let
  step = name: script: {inherit name script;};
  inherit (lib) optional;
  initialise = release:
    optional (release ? install) (step "install" release.install)
    ++ optional (release ? populate) (step "populate" release.populate)
    ++ [(step "verify" (release.verify null))];
  version =
    if previous == null
    then null
    else previous.version;
in
  assert previous == null || (previous ? populate && candidate ? populate);
    (
      if previous == null
      then initialise candidate
      else
        initialise previous
        ++ [
          (step "upgrade" candidate.install)
          (step "verify upgrade" (candidate.verify version))
        ]
    )
    ++ optional (candidate ? restart) (step "restart" candidate.restart)
    ++ optional (candidate ? restart) (step "verify restart" (candidate.verify version))
