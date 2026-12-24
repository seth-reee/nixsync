# nixsync

A lightweight, pull-based deployment service for NixOS machines using classic
non-flake configurations. Each machine periodically fetches a Git branch,
builds the configuration locally, activates the resulting system, and updates
its shared configuration files.

## Install

Clone this project and import
its module from your machine's `/etc/nixos/configuration.nix`.

```bash
sudo git clone https://github.com/seth-reee/nixsync.git /etc/nixsync
```

```nix
{
  imports = [
    ./hardware-configuration.nix
    /etc/nixsync
    ./common.nix
    ./hosts/my-machine
  ];

  services.nixos-sync = {
    enable = true;
    repository = "https://git.example.org/admin/nixos-config.git";
    branch = "master";
    managedPaths = [ "common.nix" "hosts" "modules" ];
    interval = "15min";
  };
}
```

The configuration repository must contain the listed top-level files and
directories. Keep the entry point and hardware configuration on each machine.
Adjust the imports and managed paths to match your repository. The machine must
already have a working configuration and a local Nixpkgs channel or tree.
Set `nixpkgsPath` if it differs from
`/nix/var/nix/profiles/per-user/root/channels/nixos`.

For a private HTTPS repository, add these settings:

```nix
services.nixos-sync.username = "my-account";
services.nixos-sync.tokenFile = "/etc/nixos-sync/token";
```

Create the token file with root ownership and mode 0600, and use a read-only
repository token. Systemd supplies it to the worker through LoadCredential.
For a public repository, leave tokenFile at its default of null.

Activate with `sudo nixos-rebuild switch --no-flake`, then run `nixsync`.

### Atomic layout

For a new install or a planned migration, set
`services.nixos-sync.atomicLayout = true;` and import the managed files
through `./managed` in your machine-local entry point. For example:

```nix
imports = [
  ./hardware-configuration.nix
  /etc/nixsync
  ./managed/common.nix
  ./managed/hosts/my-machine
];
```

Seed `/etc/nixos/managed` as a symlink to a root-owned directory containing
the current managed files before activating this configuration. Ensure all
paths in `managedPaths` are present. Keep machine-local files outside that
directory. On the first successful sync, nixsync replaces the symlink with
one pointing to a complete snapshot under `/var/lib/nixos-sync-deployments`.
Subsequent syncs switch the symlink atomically. An existing installation
continues to use its original layout unless you enable this option.

## Commands

| Command | Purpose |
| --- | --- |
| `nixsync` | Trigger a deployment immediately |
| `nixsync --retry` | Retry the current upstream commit after a failed activation |
| `nixsync-status` | Show service, timer, and deployed commit |
| `nixsync-logs` | Show recent deployment logs |
| `nixsync-upgrade` | Update the root channel, build the deployed configuration, show package changes, and activate it |
| `nixsync-rebuild switch` | Rebuild using machine-local settings and the last deployed shared files |
| `nixsync-rebuild rollback` | Roll back to the previous system generation |

Set `automatic = false;` for manual-only deployments. The timer otherwise
starts one minute after activation and checks again 15 minutes after the
previous run finishes.

## Optional KDE Plasma updater

With KDE Plasma 6 already enabled, add the NixOS Updates widget by setting:

```nix
services.nixos-sync.plasmaUpdater = {
  enable = true;
  channel = "nixos-unstable"; # Set this to the official channel your machine follows.
};
```

After rebuilding, open the system tray settings and enable **NixOS Updates**
if it is hidden. The widget shows nixsync health, firmware updates, and
reboot status. It can trigger a sync or run the manual channel upgrade in
Konsole. Leave `channel` unset to skip upstream channel comparisons while
keeping the other features available. Enabling the addon also enables
fwupd by default.

## Deployment behavior

- A dedicated checkout in `/var/lib/nixos-sync/checkout` rejects dirty working
  trees and non-fast-forward history.
- The worker copies the existing machine configuration into a temporary
  directory and overlays the configured managed paths from Git.
- It builds against the existing local Nixpkgs tree and activates the exact
  built store path. The sync service and timer never update channels or reboot.
  Run `nixsync-upgrade` explicitly to update the root channel under the same lock.
- After successful activation, it replaces the shared paths in `/etc/nixos`
  or atomically publishes the snapshot when configured, then records the deployed commit in `/var/lib/nixos-sync/last-deployed`.
- The worker, helper rebuild commands, and wrapped root nixos-rebuild share
  `/run/nixos-sync.lock`. External deployment scripts can acquire the same lock.

If activation fails, `nixsync-status` shows the failed commit, exit code, and
timestamp. With sync monitoring and notifications enabled, the Plasma widget
checks for failures every minute and alerts once per failed attempt. nixsync skips that commit on subsequent checks and will try a newer
commit when one arrives. Inspect `nixsync-logs` and the live system before
running `nixsync --retry`. A failed switch can leave parts of the new generation
running while the last successful deployment record still points to the
previous commit. Fetch and build failures remain eligible for automatic retry.

Push access to the deployed branch is effectively root access on enrolled
machines. Protect the branch against force-pushes and restrict write access.

To recover from a bad deployment, pause the timer with
`sudo systemctl mask --runtime --now nixos-sync.timer`, roll back if needed,
push a corrective commit, then unmask and restart the timer. The deployed
commit marker records the last successful Git deployment even after a manual
system rollback.

## Development

Run `./check.sh` with a working non-flake Nixpkgs search path. It checks Bash
syntax and builds the systemd unit and worker, including ShellCheck.

## License

[MIT](LICENSE).
