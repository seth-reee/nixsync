#!/usr/bin/env python3
"""Read-only status probe for the NixOS System Updates Plasma tray applet.

Checks:
  - NixOS channel revision and age vs running system
  - Reboot requirement (/run/booted-system vs /run/current-system + fwupd)
  - nixos-sync systemd service/timer health
  - fwupd firmware updates

Outputs a single JSON object to stdout and exits 0.
"""

from __future__ import annotations

import argparse
import datetime as dt
import email.utils
import json
import os
import re
import shutil
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

# Substituted with Nix store paths during packaging.
SYSTEMCTL = "systemctl"
JOURNALCTL = "journalctl"
FWUPDMGR = "fwupdmgr"
NOTIFY_SEND = "notify-send"

CHANNEL_NAME = "nixos-unstable"
CHANNEL_REV_URL = f"https://channels.nixos.org/{CHANNEL_NAME}/git-revision"
LOCAL_CHANNEL_DIR = Path("/nix/var/nix/profiles/per-user/root/channels/nixos")
CURRENT_SYSTEM = Path("/run/current-system")
BOOTED_SYSTEM = Path("/run/booted-system")
SYNC_FAILURE_FILE = Path("/var/lib/nixos-sync-status/last-failed-activation")

CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "nixos-updates-plasmoid"
UPSTREAM_CACHE_FILE = CACHE_DIR / f"upstream_cache-{CHANNEL_NAME}.json"
REV_DATES_FILE = CACHE_DIR / "rev_dates.json"
NOTIFY_STATE_FILE = CACHE_DIR / "notify_state.json"
UPSTREAM_CACHE_TTL_SECS = 300
MIN_VALID_EPOCH = 946684800  # 2000-01-01T00:00:00Z; filters Nix store epoch=1 mtimes


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def load_json_file(path: Path) -> dict[str, Any]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_json_file(path: Path, data: dict[str, Any]) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        tmp.replace(path)
    except OSError:
        pass


def run_cmd(cmd: list[str], timeout: float = 10.0) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["LC_ALL"] = "C"
    return subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        timeout=timeout,
        env=env,
        check=False,
    )


def short_rev(rev: str) -> str:
    return rev[:7] if rev else ""


def parse_nixos_version(version_str: str) -> dict[str, Any]:
    """Parse /run/current-system/nixos-version into release, date, and rev."""
    info: dict[str, Any] = {
        "raw": version_str,
        "release": "",
        "date": "",
        "rev": "",
    }
    if not version_str:
        return info

    # Format: 26.11.20261215.a1b2c3d (or 26.11pre987654.a1b2c3d)
    m_dated = re.match(r"^(\d{2}\.\d{2})\.(\d{4})(\d{2})(\d{2})\.([0-9a-f]{7,40})", version_str)
    if m_dated:
        info["release"] = m_dated.group(1)
        info["date"] = f"{m_dated.group(2)}-{m_dated.group(3)}-{m_dated.group(4)}"
        info["rev"] = m_dated.group(5)
        return info

    m_pre = re.match(r"^(\d{2}\.\d{2})[^.]*\.([0-9a-f]{7,40})", version_str)
    if m_pre:
        info["release"] = m_pre.group(1)
        info["rev"] = m_pre.group(2)
        return info

    return info


def fetch_upstream_channel(force: bool = False) -> dict[str, Any]:
    now = time.time()
    cached = load_json_file(UPSTREAM_CACHE_FILE)

    if not force and cached.get("rev") and (now - float(cached.get("fetched_at", 0))) < UPSTREAM_CACHE_TTL_SECS:
        result = dict(cached)
        result["stale"] = False
        result["error"] = ""
        return result

    req = urllib.request.Request(
        CHANNEL_REV_URL,
        headers={"User-Agent": "nixos-updates-plasmoid/1.0"},
    )
    try:
        with urllib.request.urlopen(req, timeout=12) as resp:
            body = resp.read().decode("utf-8", errors="replace").strip()
            final_url = resp.geturl()
            last_mod = resp.headers.get("Last-Modified", "")

        if not re.fullmatch(r"[0-9a-f]{7,40}", body):
            raise ValueError(f"unexpected revision response: {body[:40]!r}")

        upstream_ts: float | None = None
        upstream_date = ""
        if last_mod:
            parsed_dt = email.utils.parsedate_to_datetime(last_mod)
            if parsed_dt.tzinfo is None:
                parsed_dt = parsed_dt.replace(tzinfo=dt.timezone.utc)
            upstream_ts = parsed_dt.timestamp()
            upstream_date = parsed_dt.astimezone(dt.timezone.utc).strftime("%Y-%m-%d")

        release_name = ""
        m_rel = re.search(r"/(nixos-[^/]+)/git-revision$", final_url)
        if m_rel:
            release_name = m_rel.group(1)

        fresh = {
            "rev": body,
            "date": upstream_date,
            "timestamp": upstream_ts,
            "release_name": release_name,
            "fetched_at": now,
            "stale": False,
            "error": "",
        }
        save_json_file(UPSTREAM_CACHE_FILE, fresh)
        return fresh
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
        err_msg = str(getattr(exc, "reason", exc)) or exc.__class__.__name__
        if cached.get("rev"):
            fallback = dict(cached)
            fallback["stale"] = True
            fallback["error"] = f"Offline ({err_msg})"
            return fallback
        return {
            "rev": "",
            "date": "",
            "timestamp": None,
            "release_name": "",
            "fetched_at": 0,
            "stale": False,
            "error": f"Failed to check {CHANNEL_NAME}: {err_msg}",
        }


def lookup_rev_date(rev: str, rev_dates: dict[str, Any]) -> str:
    """Resolve YYYY-MM-DD commit date for a Nixpkgs rev, using a persistent cache."""
    if not rev:
        return ""
    if rev in rev_dates and isinstance(rev_dates[rev], str):
        return rev_dates[rev]
    # Also match by 7+ char prefix if a full SHA was cached.
    for cached_rev, cached_date in rev_dates.items():
        if isinstance(cached_date, str) and (cached_rev.startswith(rev) or rev.startswith(cached_rev)):
            return cached_date

    req = urllib.request.Request(
        f"https://api.github.com/repos/NixOS/nixpkgs/commits/{rev}",
        headers={
            "User-Agent": "nixos-updates-plasmoid/1.0",
            "Accept": "application/vnd.github+json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            payload = json.loads(resp.read().decode("utf-8", errors="replace"))
        commit_date = str(
            ((payload.get("commit") or {}).get("committer") or {}).get("date", "")
            or ((payload.get("commit") or {}).get("author") or {}).get("date", "")
        )[:10]
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", commit_date):
            rev_dates[rev] = commit_date
            save_json_file(REV_DATES_FILE, rev_dates)
            return commit_date
    except (urllib.error.URLError, TimeoutError, OSError, ValueError):
        pass
    return ""


def fallback_profile_date() -> tuple[str, float | None]:
    """Use non-store profile symlink lstat mtimes (never /nix/store epoch=1)."""
    for candidate in (
        Path("/nix/var/nix/profiles/per-user/root/channels"),
        Path("/nix/var/nix/profiles/system"),
    ):
        try:
            st = os.lstat(candidate)
            if st.st_mtime >= MIN_VALID_EPOCH:
                date_str = dt.datetime.fromtimestamp(st.st_mtime, tz=dt.timezone.utc).strftime("%Y-%m-%d")
                return date_str, st.st_mtime
        except OSError:
            continue
    return "", None


def check_channel(threshold_days: int, force: bool = False) -> dict[str, Any]:
    ver = parse_nixos_version(read_text(CURRENT_SYSTEM / "nixos-version"))
    installed_rev = ver["rev"]
    installed_date = ver["date"]

    local_rev = read_text(LOCAL_CHANNEL_DIR / ".git-revision")
    if local_rev and not re.fullmatch(r"[0-9a-f]{7,40}", local_rev):
        local_rev = ""

    # Upgrade short installed_rev to full 40-char rev when it matches the local channel.
    if installed_rev and local_rev and local_rev.startswith(installed_rev):
        installed_rev = local_rev

    local_channel_newer = bool(
        local_rev
        and installed_rev
        and not local_rev.startswith(installed_rev)
        and not installed_rev.startswith(local_rev)
    )

    upstream = fetch_upstream_channel(force=force)
    upstream_rev = str(upstream.get("rev", ""))
    upstream_date = str(upstream.get("date", ""))
    upstream_ts = upstream.get("timestamp")

    rev_dates = load_json_file(REV_DATES_FILE)
    if upstream_rev and upstream_date and rev_dates.get(upstream_rev) != upstream_date:
        rev_dates[upstream_rev] = upstream_date
        save_json_file(REV_DATES_FILE, rev_dates)

    up_to_date = bool(
        installed_rev
        and upstream_rev
        and (upstream_rev.startswith(installed_rev) or installed_rev.startswith(upstream_rev))
    )
    update_available = bool(upstream_rev and not up_to_date)

    installed_ts: float | None = None
    if not installed_date:
        if up_to_date and upstream_date:
            installed_date = upstream_date
        elif installed_rev:
            installed_date = lookup_rev_date(installed_rev, rev_dates)

    if installed_date:
        try:
            d = dt.date.fromisoformat(installed_date)
            installed_ts = dt.datetime(d.year, d.month, d.day, 12, 0, tzinfo=dt.timezone.utc).timestamp()
        except ValueError:
            installed_date = ""
            installed_ts = None

    if not installed_date:
        installed_date, installed_ts = fallback_profile_date()

    days_behind = 0
    if update_available:
        if installed_date and upstream_date:
            try:
                d_inst = dt.date.fromisoformat(installed_date)
                d_up = dt.date.fromisoformat(upstream_date)
                days_behind = max(0, (d_up - d_inst).days)
            except ValueError:
                days_behind = 0
        elif installed_ts is not None and isinstance(upstream_ts, (int, float)):
            days_behind = max(0, int((upstream_ts - installed_ts) // 86400))

    meets_threshold = bool(
        update_available and (threshold_days <= 0 or days_behind >= threshold_days)
    ) or local_channel_newer

    compare_url = ""
    if update_available and installed_rev and upstream_rev:
        compare_url = f"https://github.com/NixOS/nixpkgs/compare/{installed_rev}...{upstream_rev}"

    return {
        "channel": CHANNEL_NAME,
        "installed_version": ver["raw"],
        "installed_rev": installed_rev,
        "installed_short": short_rev(installed_rev),
        "installed_date": installed_date,
        "local_channel_rev": local_rev,
        "local_channel_short": short_rev(local_rev),
        "local_channel_newer": local_channel_newer,
        "upstream_rev": upstream_rev,
        "upstream_short": short_rev(upstream_rev),
        "upstream_date": upstream_date,
        "upstream_release": upstream.get("release_name", ""),
        "up_to_date": up_to_date,
        "update_available": update_available,
        "days_behind": days_behind,
        "threshold_days": threshold_days,
        "meets_threshold": meets_threshold,
        "compare_url": compare_url,
        "stale": bool(upstream.get("stale", False)),
        "error": str(upstream.get("error", "")),
    }


def check_reboot() -> dict[str, Any]:
    reasons: list[str] = []
    booted_path = ""
    current_path = ""

    try:
        if BOOTED_SYSTEM.exists():
            booted_path = os.path.realpath(BOOTED_SYSTEM)
        if CURRENT_SYSTEM.exists():
            current_path = os.path.realpath(CURRENT_SYSTEM)
    except OSError:
        pass

    checks = [
        ("kernel", "Kernel updated"),
        ("initrd", "Initrd updated"),
        ("kernel-modules", "Kernel modules updated"),
        ("systemd", "systemd updated"),
    ]
    for name, label in checks:
        b = BOOTED_SYSTEM / name
        c = CURRENT_SYSTEM / name
        if b.exists() and c.exists():
            try:
                if os.path.realpath(b) != os.path.realpath(c):
                    reasons.append(label)
            except OSError:
                pass

    return {
        "required": len(reasons) > 0,
        "reasons": reasons,
        "booted_path": booted_path,
        "current_path": current_path,
    }


def systemctl_show(unit: str, props: list[str]) -> dict[str, str]:
    try:
        res = run_cmd([SYSTEMCTL, "show", unit, f"--property={','.join(props)}"], timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return {}
    out: dict[str, str] = {}
    for line in res.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def clean_systemd_timestamp(raw: str) -> str:
    if not raw or raw in ("n/a", "0"):
        return ""
    # Trim leading weekday/timezone clutter if long, keep readable local timestamp.
    return raw


def format_next_timer_run(unit: str) -> str:
    """Read next elapse wall-clock time via systemctl list-timers --output=json."""
    try:
        res = run_cmd([SYSTEMCTL, "list-timers", "--no-pager", "--output=json", unit], timeout=5)
        if res.returncode == 0 and res.stdout.strip():
            items = json.loads(res.stdout)
            if isinstance(items, list) and items:
                nxt = items[0].get("next")
                if isinstance(nxt, (int, float)) and nxt > 0:
                    target = dt.datetime.fromtimestamp(nxt / 1_000_000.0).astimezone()
                    remaining = max(0, int(target.timestamp() - time.time()))
                    if remaining < 60:
                        rel = f"in {remaining}s"
                    elif remaining < 3600:
                        rel = f"in {remaining // 60}m"
                    else:
                        rel = f"in {remaining // 3600}h {(remaining % 3600) // 60}m"
                    return f"{target.strftime('%H:%M')} ({rel})"
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    return ""


def check_sync() -> dict[str, Any]:
    svc = systemctl_show(
        "nixos-sync.service",
        [
            "LoadState",
            "ActiveState",
            "SubState",
            "Result",
            "ExecMainExitTimestamp",
            "ExecMainStatus",
            "InvocationID",
            "StateChangeTimestamp",
        ],
    )
    tmr = systemctl_show(
        "nixos-sync.timer",
        [
            "LoadState",
            "ActiveState",
            "NextElapseUSecRealtime",
            "LastTriggerUSec",
        ],
    )

    enabled = svc.get("LoadState") == "loaded"
    if not enabled:
        return {
            "enabled": False,
            "healthy": True,
            "failed": False,
            "syncing": False,
            "timer_active": False,
            "result": "",
            "active_state": "",
            "last_run": "",
            "next_run": "",
            "invocation_id": "",
            "error_detail": "",
        }

    active_state = svc.get("ActiveState", "")
    result = svc.get("Result", "")
    syncing = active_state == "activating"
    failed = active_state == "failed" or (result not in ("", "success") and not syncing)
    timer_active = tmr.get("LoadState") == "loaded" and tmr.get("ActiveState") == "active"

    last_run = clean_systemd_timestamp(svc.get("ExecMainExitTimestamp", ""))
    if not last_run:
        last_run = clean_systemd_timestamp(svc.get("StateChangeTimestamp", ""))
    next_run = ""
    if timer_active:
        next_run = format_next_timer_run("nixos-sync.timer") or clean_systemd_timestamp(
            tmr.get("NextElapseUSecRealtime", "")
        )

    error_detail = ""
    failure_key = ""
    record = read_text(SYNC_FAILURE_FILE)
    failure = re.fullmatch(r"([0-9a-f]{40}|[0-9a-f]{64}) ([0-9]+) ([0-9T:.Z-]+)", record)
    if failure:
        commit, exit_code, timestamp = failure.groups()
        failure_key = record
        failed = True
        error_detail = (
            f"Commit {commit[:12]} failed to activate (exit {exit_code}). "
            "Run nixsync-logs for details or nixsync --retry to retry."
        )
    elif failed:
        try:
            jres = run_cmd(
                [JOURNALCTL, "-u", "nixos-sync.service", "-n", "6", "--no-pager", "-o", "cat"],
                timeout=3,
            )
            if jres.returncode == 0:
                lines = [ln.strip() for ln in jres.stdout.splitlines() if ln.strip()]
                if lines:
                    error_detail = lines[-1]
        except (OSError, subprocess.TimeoutExpired):
            pass

    return {
        "enabled": True,
        "healthy": not failed,
        "failed": failed,
        "syncing": syncing,
        "timer_active": timer_active,
        "result": result,
        "active_state": active_state,
        "last_run": last_run,
        "next_run": next_run,
        "invocation_id": svc.get("InvocationID", ""),
        "error_detail": error_detail,
        "failure_key": failure_key,
    }


def check_fwupd() -> dict[str, Any]:
    svc = systemctl_show("fwupd.service", ["LoadState", "ActiveState"])
    fwupdmgr_bin = FWUPDMGR if os.path.isabs(FWUPDMGR) else (shutil.which(FWUPDMGR) or "")

    if svc.get("LoadState") != "loaded" or not fwupdmgr_bin or not os.path.exists(fwupdmgr_bin):
        return {
            "enabled": False,
            "available": False,
            "updates": [],
            "update_count": 0,
            "has_urgent": False,
            "needs_reboot": False,
            "updatable_devices": 0,
            "error": "",
        }

    updates: list[dict[str, Any]] = []
    has_urgent = False
    error = ""

    try:
        res = run_cmd([fwupdmgr_bin, "get-updates", "--json"], timeout=15)
        # fwupdmgr returns 0 when updates exist, 2 when nothing to do / no updates.
        if res.returncode == 0 and res.stdout.strip():
            payload = json.loads(res.stdout)
            for dev in payload.get("Devices", []):
                releases = dev.get("Releases") or []
                if not releases:
                    continue
                rel = releases[0]
                urgency = str(rel.get("Urgency", "unknown")).lower()
                if urgency in ("high", "critical"):
                    has_urgent = True
                updates.append(
                    {
                        "device": str(dev.get("Name", "Unknown device")),
                        "current_version": str(dev.get("Version", "")),
                        "new_version": str(rel.get("Version", "")),
                        "urgency": urgency,
                        "summary": str(rel.get("Summary", "")),
                    }
                )
        elif res.returncode == 2:
            pass
        else:
            combined = (res.stderr or res.stdout or "").strip()
            low = combined.lower()
            if "no updatable devices" in low or "no updates" in low or "nothing to do" in low:
                pass
            elif combined:
                error = combined.splitlines()[-1]
            else:
                error = f"fwupdmgr exited with code {res.returncode}"
    except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
        error = f"fwupd check failed: {exc}"

    needs_reboot = False
    updatable_devices = 0
    try:
        dres = run_cmd([fwupdmgr_bin, "get-devices", "--json"], timeout=10)
        if dres.returncode == 0 and dres.stdout.strip():
            dpayload = json.loads(dres.stdout)
            for dev in dpayload.get("Devices", []):
                flags = dev.get("Flags") or []
                if "updatable" in flags:
                    updatable_devices += 1
                # FwupdUpdateState: Pending (1) or NeedsReboot (4).
                if dev.get("UpdateState") in (1, 4):
                    needs_reboot = True
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass

    return {
        "enabled": True,
        "available": True,
        "updates": updates,
        "update_count": len(updates),
        "has_urgent": has_urgent,
        "needs_reboot": needs_reboot,
        "updatable_devices": updatable_devices,
        "error": error,
    }


def send_notification(title: str, body: str, icon: str, urgency: str = "normal") -> bool:
    bin_path = NOTIFY_SEND if os.path.isabs(NOTIFY_SEND) else (shutil.which(NOTIFY_SEND) or "")
    if not bin_path or not os.path.exists(bin_path):
        return False
    try:
        return run_cmd(
            [
                bin_path,
                "-a",
                "NixOS Updates",
                "-i",
                icon,
                "-u",
                urgency,
                title,
                body,
            ],
            timeout=5,
        ).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def maybe_notify(result: dict[str, Any]) -> None:
    state = load_json_file(NOTIFY_STATE_FILE)
    changed = False

    sync = result.get("sync") or {}
    if sync.get("enabled") and sync.get("failed"):
        key = sync.get("failure_key") or sync.get("invocation_id") or sync.get("last_run") or "failed"
        if state.get("sync_failed_key") != key:
            detail = sync.get("error_detail") or f"Result: {sync.get('result', 'failed')}"
            if send_notification(
                "NixOS Config Sync Failed",
                detail,
                "dialog-error",
                urgency="critical",
            ):
                state["sync_failed_key"] = key
                changed = True

    reboot = result.get("reboot") or {}
    if reboot.get("required"):
        key = f"{reboot.get('booted_path', '')}:{','.join(reboot.get('reasons') or [])}"
        if state.get("reboot_key") != key:
            reasons = ", ".join(reboot.get("reasons") or ["System components updated"])
            send_notification(
                "Reboot Required",
                reasons,
                "system-reboot",
                urgency="normal",
            )
            state["reboot_key"] = key
            changed = True

    channel = result.get("channel") or {}
    if channel.get("meets_threshold"):
        key = channel.get("upstream_rev") or "local-newer"
        if state.get("channel_key") != key:
            if channel.get("local_channel_newer"):
                body = "Local nixos channel has been updated and is ready to rebuild."
            else:
                days = int(channel.get("days_behind", 0))
                day_label = f"{days} day" if days == 1 else f"{days} days"
                body = f"{channel.get('channel', CHANNEL_NAME)} is {day_label} ahead of your running system."
            send_notification(
                "NixOS Updates Available",
                body,
                "update-low",
                urgency="normal",
            )
            state["channel_key"] = key
            changed = True

    fwupd = result.get("fwupd") or {}
    if fwupd.get("enabled") and int(fwupd.get("update_count", 0)) > 0:
        updates = fwupd.get("updates") or []
        key = "|".join(sorted(f"{u.get('device')}:{u.get('new_version')}" for u in updates))
        if state.get("fwupd_key") != key:
            count = len(updates)
            names = ", ".join(u.get("device", "") for u in updates[:3])
            suffix = "" if count <= 3 else f" (+{count - 3} more)"
            send_notification(
                f"Firmware Updates Available ({count})",
                f"{names}{suffix}",
                "update-high" if fwupd.get("has_urgent") else "update-low",
                urgency="normal",
            )
            state["fwupd_key"] = key
            changed = True

    if changed:
        save_json_file(NOTIFY_STATE_FILE, state)


def main() -> int:
    parser = argparse.ArgumentParser(description="Check NixOS updates, sync health, and fwupd status.")
    parser.add_argument("--threshold-days", type=int, default=3)
    parser.add_argument("--check-channel", action=argparse.BooleanOptionalAction, default=True)
    parser.add_argument("--check-sync", action=argparse.BooleanOptionalAction, default=True)
    parser.add_argument("--check-fwupd", action=argparse.BooleanOptionalAction, default=True)
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--notify", action="store_true")
    parser.add_argument("--sync-only", action="store_true")
    args = parser.parse_args()

    if args.sync_only:
        result = {"sync": check_sync() if args.check_sync else None}
        if args.notify:
            maybe_notify(result)
        print(json.dumps(result))
        return 0

    threshold_days = max(0, args.threshold_days)

    channel = check_channel(threshold_days=threshold_days, force=args.force) if args.check_channel and CHANNEL_NAME else None
    reboot = check_reboot()
    sync = check_sync() if args.check_sync else None
    fwupd = check_fwupd() if args.check_fwupd else None

    if fwupd and fwupd.get("needs_reboot"):
        if "Firmware update pending reboot" not in reboot["reasons"]:
            reboot["reasons"].append("Firmware update pending reboot")
        reboot["required"] = True

    sync_failed = bool(sync and sync.get("enabled") and sync.get("failed"))
    reboot_required = bool(reboot.get("required"))
    channel_due = bool(channel and channel.get("meets_threshold"))
    fwupd_count = int(fwupd.get("update_count", 0)) if fwupd and fwupd.get("enabled") else 0
    fwupd_urgent = bool(fwupd and fwupd.get("has_urgent"))

    if sync_failed:
        overall = "error"
    elif reboot_required:
        overall = "reboot"
    elif channel_due or fwupd_count > 0:
        overall = "updates"
    else:
        overall = "ok"

    badge_count = (1 if channel_due else 0) + fwupd_count
    tray_active = bool(sync_failed or reboot_required or channel_due or fwupd_count > 0)
    needs_attention = bool(sync_failed or fwupd_urgent)

    result: dict[str, Any] = {
        "checked_at": dt.datetime.now().strftime("%H:%M"),
        "overall": overall,
        "tray_active": tray_active,
        "needs_attention": needs_attention,
        "badge_count": badge_count,
        "reboot": reboot,
        "channel": channel,
        "sync": sync,
        "fwupd": fwupd,
    }

    if args.notify:
        maybe_notify(result)

    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
