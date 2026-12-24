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

## Commands

| Command | Purpose |
| --- | --- |
| `nixsync` | Trigger a deployment immediately |
| `nixsync-status` | Show service, timer, and deployed commit |
| `nixsync-logs` | Show recent deployment logs |
| `nixsync-rebuild switch` | Rebuild using machine-local settings and the last deployed shared files |
| `nixsync-rebuild rollback` | Roll back to the previous system generation |

Set `automatic = false;` for manual-only deployments. The timer otherwise
starts one minute after activation and checks again 15 minutes after the
previous run finishes.

## Deployment behavior

- A dedicated checkout in `/var/lib/nixos-sync/checkout` rejects dirty working
  trees and non-fast-forward history.
- The worker copies the existing machine configuration into a temporary
  directory and overlays the configured managed paths from Git.
- It builds against the existing local Nixpkgs tree and activates the exact
  built store path. It never updates channels or reboots automatically.
- After successful activation, it replaces the shared paths in `/etc/nixos`
  and records the deployed commit in `/var/lib/nixos-sync/last-deployed`.
- The worker, helper rebuild commands, and wrapped root nixos-rebuild share
  `/run/nixos-sync.lock`. External deployment scripts can acquire the same lock.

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
