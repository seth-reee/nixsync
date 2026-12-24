{ config, lib, pkgs, ... }:

let
  cfg = config.services.nixos-sync;
  inherit (lib) mkEnableOption mkIf mkOption types;

  worker = pkgs.writeShellApplication {
    name = "nixos-sync-worker";
    runtimeInputs = [
      pkgs.coreutils pkgs.git pkgs.gnutar pkgs.nixos-rebuild-ng
      pkgs.systemd pkgs.util-linux config.nix.package
    ];
    text = ''
      readonly branch=${lib.escapeShellArg cfg.branch}
      readonly nixpkgs_path=${lib.escapeShellArg cfg.nixpkgsPath}
      readonly repository=${lib.escapeShellArg cfg.repository}
      readonly username=${lib.escapeShellArg cfg.username}
      readonly use_token=${if cfg.tokenFile == null then "false" else "true"}
      readonly atomic_layout=${if cfg.atomicLayout then "true" else "false"}
      readonly -a managed_paths=(${lib.escapeShellArgs cfg.managedPaths})
    '' + builtins.readFile ./nixos-sync.sh;
  };

  command = name: body: pkgs.writeShellScriptBin name body;
  systemctl = "${pkgs.systemd}/bin/systemctl";
  sudo = "/run/wrappers/bin/sudo";
  workerBin = "${worker}/bin/nixos-sync-worker";
in
{
  options.services.nixos-sync = {
    enable = mkEnableOption "synchronization from a Git NixOS configuration repository";

    automatic = mkOption {
      type = types.bool;
      default = true;
      description = "Run synchronization on a timer as well as on demand.";
    };

    interval = mkOption {
      type = types.str;
      default = "15min";
      example = "30min";
      description = "systemd time span between the end of a sync and the next check.";
    };

    branch = mkOption {
      type = types.str;
      default = "master";
      description = "Branch in the configuration repository to deploy. Its history must fast-forward.";
    };

    repository = mkOption {
      type = types.str;
      example = "https://git.example.org/admin/nixos-config.git";
      description = "HTTPS URL of the configuration repository, without credentials.";
    };

    managedPaths = mkOption {
      type = types.listOf types.str;
      default = [ "common.nix" "hosts" "modules" ];
      description = "Top-level files and directories managed by the configuration repository.";
    };

    atomicLayout = mkEnableOption ''
      atomic publication through /etc/nixos/managed. The local configuration
      must import repository files through ./managed
    '';

    username = mkOption {
      type = types.str;
      default = "git";
      description = "HTTPS Git authentication username.";
    };

    tokenFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/etc/nixos-sync/token";
      description = "Root-only HTTPS access token outside the Nix store, or null for public repositories.";
    };

    nixpkgsPath = mkOption {
      type = types.str;
      default = "/nix/var/nix/profiles/per-user/root/channels/nixos";
      description = "Existing local Nixpkgs tree or channel link used for non-flake rebuilds.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.match "https://[^/@?#]+/[^@?#]+" cfg.repository != null;
        message = "services.nixos-sync.repository must be an HTTPS URL without credentials.";
      }
      {
        assertion = cfg.managedPaths != [] && lib.unique cfg.managedPaths == cfg.managedPaths
          && lib.all (path: builtins.match "[a-zA-Z0-9_][a-zA-Z0-9_.-]*" path != null
            && !(lib.elem path [ "configuration.nix" "hardware-configuration.nix" "local.nix" "nixsync-local.nix" ])) cfg.managedPaths;
        message = "services.nixos-sync.managedPaths must contain unique top-level names and exclude machine-local configuration files.";
      }
      {
        assertion = !cfg.atomicLayout || !(lib.elem "managed" cfg.managedPaths);
        message = "services.nixos-sync.atomicLayout reserves /etc/nixos/managed for its deployment symlink.";
      }
      {
        assertion = cfg.tokenFile == null || (lib.hasPrefix "/" cfg.tokenFile && !lib.hasPrefix "/nix/store/" cfg.tokenFile);
        message = "services.nixos-sync.tokenFile must be an absolute path outside the Nix store.";
      }
      {
        assertion = lib.hasPrefix "/" cfg.nixpkgsPath;
        message = "services.nixos-sync.nixpkgsPath must be an absolute path.";
      }
    ];

    environment.systemPackages = [
      (lib.hiPrio (command "nixos-rebuild" ''
        if (( EUID == 0 )); then
          if [[ ! /proc/self/fd/9 -ef /run/nixos-sync.lock ]]; then
            mode=$(umask)
            umask 077
            exec 9>/run/nixos-sync.lock
            umask "$mode"
          fi
          ${pkgs.util-linux}/bin/flock --nonblock 9 || {
            echo "nixos-rebuild: another synchronization, deployment or rebuild is running" >&2
            exit 1
          }
        fi
        exec ${config.system.build.nixos-rebuild}/bin/nixos-rebuild "$@"
      ''))
      (command "nixsync" ''
        case "$#:''${1:-}" in
          0:) exec ${sudo} ${systemctl} start nixos-sync.service ;;
          1:--retry) exec ${sudo} ${systemctl} start nixos-sync-retry.service ;;
          *) echo "usage: nixsync [--retry]" >&2; exit 2 ;;
        esac
      '')
      (command "nixsync-status" ''
        ${systemctl} show nixos-sync.service --property=ActiveState,SubState,Result
        ${systemctl} show nixos-sync.timer --property=LoadState,ActiveState,NextElapseUSecMonotonic
        ${systemctl} list-timers --all --no-pager nixos-sync.timer
        exec ${sudo} ${workerBin} status
      '')
      (command "nixsync-logs" ''
        exec ${sudo} ${pkgs.systemd}/bin/journalctl --unit=nixos-sync.service --unit=nixos-sync-retry.service --lines=60 --no-pager "$@"
      '')
      (command "nixsync-upgrade" ''
        exec ${sudo} ${workerBin} upgrade "$@"
      '')
      (command "nixsync-rebuild" ''
        exec ${sudo} ${workerBin} rebuild "$@"
      '')
    ];

    systemd.services = let
      syncService = {
        description = "Synchronize NixOS configuration from Git";
        after = [ "network.target" ];
        restartIfChanged = false;
        stopIfChanged = false;
        unitConfig.X-StopOnRemoval = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${workerBin} sync";
          StateDirectory = "nixos-sync";
          StateDirectoryMode = "0700";
          UMask = "0077";
          LoadCredential = lib.optional (cfg.tokenFile != null) "git-token:${cfg.tokenFile}";
          TimeoutStartSec = "infinity";
        };
      };
    in {
      nixos-sync = syncService;
      nixos-sync-retry = lib.recursiveUpdate syncService {
        description = "Retry NixOS configuration synchronization";
        serviceConfig.ExecStart = "${workerBin} sync --retry";
      };
    };

    systemd.timers.nixos-sync = mkIf cfg.automatic {
      description = "Check Git for NixOS configuration updates";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnActiveSec = "1min";
        OnUnitInactiveSec = cfg.interval;
        AccuracySec = "1s";
      };
    };
  };
}
