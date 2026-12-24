{ lib
, stdenvNoCC
, bash
, dbus
, fwupd
, kdePackages
, libnotify
, python3
, systemd
, channelName ? "nixos-unstable"
, localChannelDir ? "/nix/var/nix/profiles/per-user/root/channels/nixos"
, upgradeHelper ? "nixos-system-upgrade"
}:

stdenvNoCC.mkDerivation {
  pname = "nixos-updates-plasmoid";
  version = "1.0.0";
  src = lib.cleanSource ./.;
  nativeBuildInputs = [ python3 ];
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    widgetDir="$out/share/plasma/plasmoids/rocks.cockatoo.nixos-updates"
    mkdir -p "$widgetDir"
    cp -r metadata.json contents "$widgetDir/"

    substituteInPlace "$widgetDir/contents/ui/main.qml" \
      --replace-fail '"python3",' '"${python3}/bin/python3",' \
      --replace-fail "var cmd = 'bash " "var cmd = '${bash}/bin/bash "

    substituteInPlace "$widgetDir/contents/scripts/check_updates.py" \
      --replace-fail 'CHANNEL_NAME = "nixos-unstable"' ${lib.escapeShellArg ("CHANNEL_NAME = " + builtins.toJSON channelName)} \
      --replace-fail 'LOCAL_CHANNEL_DIR = Path("/nix/var/nix/profiles/per-user/root/channels/nixos")' ${lib.escapeShellArg ("LOCAL_CHANNEL_DIR = Path(" + builtins.toJSON localChannelDir + ")")} \
      --replace-fail 'SYSTEMCTL = "systemctl"' 'SYSTEMCTL = "${systemd}/bin/systemctl"' \
      --replace-fail 'JOURNALCTL = "journalctl"' 'JOURNALCTL = "${systemd}/bin/journalctl"' \
      --replace-fail 'FWUPDMGR = "fwupdmgr"' 'FWUPDMGR = "${fwupd}/bin/fwupdmgr"' \
      --replace-fail 'NOTIFY_SEND = "notify-send"' 'NOTIFY_SEND = "${libnotify}/bin/notify-send"'

    substituteInPlace "$widgetDir/contents/scripts/run_action.sh" \
      --replace-fail 'KONSOLE="konsole"' 'KONSOLE="${kdePackages.konsole}/bin/konsole"' \
      --replace-fail 'DBUS_SEND="dbus-send"' 'DBUS_SEND="${dbus}/bin/dbus-send"' \
      --replace-fail 'FWUPDMGR="fwupdmgr"' 'FWUPDMGR="${fwupd}/bin/fwupdmgr"' \
      --replace-fail 'UPGRADE_HELPER="nixos-system-upgrade"' 'UPGRADE_HELPER="${upgradeHelper}"'

    chmod +x \
      "$widgetDir/contents/scripts/check_updates.py" \
      "$widgetDir/contents/scripts/run_action.sh"
    patchShebangs "$widgetDir/contents/scripts"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    PYTHONPYCACHEPREFIX="$TMPDIR/pycache" ${python3}/bin/python3 -m py_compile \
      "$out/share/plasma/plasmoids/rocks.cockatoo.nixos-updates/contents/scripts/check_updates.py"
    ${bash}/bin/bash -n \
      "$out/share/plasma/plasmoids/rocks.cockatoo.nixos-updates/contents/scripts/run_action.sh"
  '';

  meta = {
    description = "KDE Plasma 6 system tray monitor for NixOS updates, nixos-sync health, and fwupd";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
