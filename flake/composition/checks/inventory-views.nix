{lib}: let
  viewsFor = import ../inventory-views.nix {inherit lib;};

  actual = viewsFor {
    hosts = {
      first = {};
      second = {};
    };
    views.model = name:
      if name == "first"
      then {peer = "second";}
      else throw "A view was evaluated for a host that did not ask for it.";
  };
in
  {pkgs, ...}: {
    inventory-views =
      assert actual.first == {model.peer = "second";};
      assert lib.attrNames actual == ["first" "second"];
        pkgs.runCommandLocal "inventory-views" {} ''touch "$out"'';
  }
