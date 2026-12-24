#!/usr/bin/env bash
set -euo pipefail

# Substituted with Nix store paths during packaging.
KONSOLE="konsole"
DBUS_SEND="dbus-send"
FWUPDMGR="fwupdmgr"
UPGRADE_HELPER="nixos-system-upgrade"

run_in_konsole() {
  local title=$1
  local script=$2
  shift 2
  "$KONSOLE" --nofork -p "tabtitle=$title" -e bash -c "$script" _ "$@"
}

case "${1:-}" in
  upgrade)
    # shellcheck disable=SC2016
    run_in_konsole "NixOS System Upgrade" '
      set -uo pipefail
      echo "==> Starting NixOS system upgrade..."
      echo
      if "$1"; then
        echo
        echo "==> Upgrade complete."
      else
        rc=$?
        echo
        echo "==> Upgrade exited with status $rc."
      fi
      echo
      read -r -p "Press Enter to close..." _
    ' "$UPGRADE_HELPER"
    ;;
  fwupd)
    # shellcheck disable=SC2016
    run_in_konsole "Firmware Updates (fwupd)" '
      set -uo pipefail
      echo "==> Refreshing LVFS firmware metadata..."
      "$1" refresh --force || true
      echo
      echo "==> Checking available firmware updates..."
      "$1" get-updates || true
      echo
      echo "==> Applying firmware updates..."
      "$1" update
      rc=$?
      echo
      if [[ $rc -eq 0 || $rc -eq 2 ]]; then
        echo "==> Firmware check/update finished."
      else
        echo "==> fwupdmgr exited with status $rc."
      fi
      echo
      read -r -p "Press Enter to close..." _
    ' "$FWUPDMGR"
    ;;
  sync)
    # shellcheck disable=SC2016
    run_in_konsole "NixOS Config Sync" '
      set -uo pipefail
      echo "==> Triggering nixos-sync..."
      if nixsync; then
        echo
        nixsync-status || true
      else
        rc=$?
        echo
        echo "==> nixsync exited with status $rc. Recent logs:"
        echo
        nixsync-logs -n 40 || true
      fi
      echo
      read -r -p "Press Enter to close..." _
    '
    ;;
  sync-logs)
    run_in_konsole "NixOS Sync Logs" '
      set -uo pipefail
      nixsync-status || true
      echo
      echo "==> Recent nixos-sync logs:"
      echo
      nixsync-logs -n 80 || true
      echo
      read -r -p "Press Enter to close..." _
    '
    ;;
  reboot)
    if ! "$DBUS_SEND" --session --dest=org.kde.LogoutPrompt --type=method_call \
        /LogoutPrompt org.kde.LogoutPrompt.promptReboot 2>/dev/null; then
      "$DBUS_SEND" --session --dest=org.kde.Shutdown --type=method_call \
        /Shutdown org.kde.Shutdown.logoutAndReboot 2>/dev/null || true
    fi
    ;;
  *)
    printf 'usage: %s {upgrade|fwupd|sync|sync-logs|reboot}\n' "$0" >&2
    exit 1
    ;;
esac
