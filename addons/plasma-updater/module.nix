{ config, lib, pkgs, ... }:

let
  sync = config.services.nixos-sync;
  cfg = sync.plasmaUpdater;
in
{
  options.services.nixos-sync.plasmaUpdater = {
    enable = lib.mkEnableOption "the NixOS Updates widget for KDE Plasma 6";

    channel = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "nixos-[a-zA-Z0-9.-]+");
      default = null;
      example = "nixos-unstable";
      description = ''
        Official channel to compare with the running system. Leave null to
        skip upstream channel checks.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = sync.enable;
        message = "services.nixos-sync.plasmaUpdater.enable requires services.nixos-sync.enable.";
      }
    ];

    services.fwupd.enable = lib.mkDefault true;

    environment.systemPackages = [ config.system.build.nixosUpdatesPlasmoid ];
    system.build.nixosUpdatesPlasmoid = pkgs.callPackage ./package.nix {
      channelName = if cfg.channel == null then "" else cfg.channel;
      localChannelDir = sync.nixpkgsPath;
      upgradeHelper = "/run/current-system/sw/bin/nixsync-upgrade";
    };
  };
}
