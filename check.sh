#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
bash -n nixos-sync.sh
nix-build --no-out-link '<nixpkgs/nixos>' -A config.systemd.units.'"nixos-sync.service"'.unit -I nixos-config="$PWD/check.nix"

nix-build --no-out-link -E '
  (import <nixpkgs/nixos> {
    configuration = { ... }: {
      imports = [ ./check.nix ];
      services.nixos-sync.plasmaUpdater = {
        enable = true;
        channel = "nixos-unstable";
      };
    };
  }).config.system.build.nixosUpdatesPlasmoid
'
