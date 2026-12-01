# Gives each host its own view of every model in `dotfiles.inventoryViews`.
# A view is evaluated only for the host that receives it.
{lib}: {
  views,
  hosts,
}:
lib.mapAttrs (name: _: lib.mapAttrs (_: view: view name) views) hosts
