# nixsync maintenance

Validate with `./check.sh` against classic Nixpkgs. Keep the standalone module
flake-free and preserve both the default layout and the opt-in atomic layout.

Check related changes in any available downstream configurations. Port
behavior that applies to each layout and run each affected repository's
checks.

Keep personal configurations and credentials out of this project. When
authorized to publish, fast-forward Forgejo and GitHub to the same validated
commit.

The optional Plasma updater is in `addons/plasma-updater/`. Keep its widget
assets and `package.nix` in sync with the private configurations. Each
repository supplies its own NixOS module to wire the widget into nixsync.
