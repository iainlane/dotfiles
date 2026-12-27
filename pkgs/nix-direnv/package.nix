# Build nix-direnv from the pinned source input on channels whose packaged
# release predates the GC-root fix. nixpkgs-unstable packages 4.0.0, which
# includes the fix, but nixos-26.11 still packages 3.2.0, and the overlay
# applies to both package sets, so stable hosts would lose the backport if
# the override were removed outright. Take the packaged release once a
# channel advances past 3.2.0.
{
  upstreamPackage,
  nixDirenvSource,
  callPackage,
  lib,
}:
(
  if lib.versionOlder "3.2.0" upstreamPackage.version
  then upstreamPackage
  else callPackage nixDirenvSource {}
).overrideAttrs (old: {
  passthru =
    (old.passthru or {})
    // {
      updateScript = null;
      maintenance = {
        source = "input";
        inputs = ["nix-direnv" "nixpkgs" "nixpkgs-stable"];
        temporary = true;
        retirement = "Remove the temporary source when every channel's packaged release includes the GC-root fix.";
      };
    };
})
