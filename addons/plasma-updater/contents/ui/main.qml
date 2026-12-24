import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    property var statusData: ({})
    property bool isLoading: false
    property bool actionRunning: false
    property bool started: false
    property string lastError: ""
    property string lastChecked: ""
    property int reqSeq: 0

    // Configuration bindings
    readonly property int thresholdDays: Plasmoid.configuration.thresholdDays !== undefined
        ? Number(Plasmoid.configuration.thresholdDays)
        : 3
    readonly property int checkIntervalMs: Math.max(1, Number(Plasmoid.configuration.checkIntervalHours || 6)) * 3600 * 1000
    readonly property bool checkChannel: Plasmoid.configuration.checkChannel !== false
    readonly property bool checkSync: Plasmoid.configuration.checkSync !== false
    readonly property bool checkFwupd: Plasmoid.configuration.checkFwupd !== false
    readonly property bool enableNotifications: Plasmoid.configuration.enableNotifications !== false
    readonly property bool alwaysShowInTray: Plasmoid.configuration.alwaysShowInTray === true

    readonly property string overall: String(statusData.overall || "ok")
    readonly property bool trayActive: statusData.tray_active === true
    readonly property bool needsAttention: statusData.needs_attention === true
    readonly property int badgeCount: Number(statusData.badge_count || 0)

    readonly property string probeScript: Qt.resolvedUrl("../scripts/check_updates.py").toString().replace(/^file:\/\//, "")
    readonly property string actionScript: Qt.resolvedUrl("../scripts/run_action.sh").toString().replace(/^file:\/\//, "")

    // Drive native System Tray visibility: hide in overflow when healthy & current.
    Plasmoid.status: {
        if (needsAttention)
            return PlasmaCore.Types.NeedsAttentionStatus
        if (trayActive || alwaysShowInTray)
            return PlasmaCore.Types.ActiveStatus
        return PlasmaCore.Types.PassiveStatus
    }

    Plasmoid.icon: {
        if (overall === "error") return "dialog-error"
        if (overall === "reboot") return "system-reboot"
        if (overall === "updates") {
            var fw = statusData.fwupd || {}
            var ch = statusData.channel || {}
            if (fw.has_urgent === true || Number(ch.days_behind || 0) >= 14)
                return "update-high"
            return "update-low"
        }
        return "update-none"
    }

    toolTipMainText: {
        if (overall === "error") return "NixOS Config Sync Failed"
        if (overall === "reboot") return "Reboot Required"
        if (overall === "updates") return "NixOS Updates Available"
        return "NixOS Up to Date"
    }

    toolTipSubText: {
        var parts = []
        var sync = statusData.sync || {}
        var reboot = statusData.reboot || {}
        var ch = statusData.channel || {}
        var fw = statusData.fwupd || {}

        if (sync.enabled && sync.failed) {
            parts.push(sync.error_detail ? ("Sync failed: " + sync.error_detail) : "nixos-sync failed")
        }
        if (reboot.required && reboot.reasons && reboot.reasons.length > 0) {
            parts.push("Reboot: " + reboot.reasons.join(", "))
        }
        if (ch.meets_threshold) {
            if (ch.local_channel_newer) {
                parts.push("Local channel updated (rebuild pending)")
            } else {
                var d = Number(ch.days_behind || 0)
                parts.push((ch.channel || "NixOS channel") + " is " + d + (d === 1 ? " day" : " days") + " ahead")
            }
        }
        if (fw.enabled && Number(fw.update_count || 0) > 0) {
            var n = Number(fw.update_count)
            parts.push(n + (n === 1 ? " firmware update" : " firmware updates"))
        }
        if (parts.length === 0) {
            if (ch.installed_short) {
                return "Running " + ch.installed_short + (lastChecked ? (" · Checked " + lastChecked) : "")
            }
            return lastChecked ? ("Checked " + lastChecked) : "Click to inspect system status"
        }
        return parts.join("\n")
    }

    preferredRepresentation: Plasmoid.formFactor === PlasmaCore.Types.Planar
        ? fullRepresentation
        : compactRepresentation
    compactRepresentation: CompactRepresentation { }
    fullRepresentation: FullRepresentation { }

    P5Support.DataSource {
        id: probeRunner
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName)
            root.isLoading = false
            probeTimeout.stop()
            var stdout = (data["stdout"] || "").trim()
            var stderr = (data["stderr"] || "").trim()
            if (stdout === "") {
                root.lastError = stderr || "No output from update check"
                return
            }
            try {
                var parsed = JSON.parse(stdout)
                if (parsed.checked_at === undefined) {
                    var updated = Object.assign({}, root.statusData, {sync: parsed.sync})
                    var failed = parsed.sync && parsed.sync.failed
                    updated.overall = failed ? "error"
                        : (updated.reboot || {}).required ? "reboot"
                        : root.badgeCount > 0 ? "updates" : "ok"
                    updated.tray_active = !!(failed || updated.overall !== "ok")
                    updated.needs_attention = !!(failed || (updated.fwupd || {}).has_urgent)
                    root.statusData = updated
                    return
                }
                root.statusData = parsed
                root.lastChecked = String(parsed.checked_at || "")
                root.lastError = ""
            } catch (e) {
                root.lastError = "Parse error: " + e.message
            }
        }
    }

    P5Support.DataSource {
        id: actionRunner
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName)
            root.actionRunning = false
            // Refresh immediately after Konsole / action completes.
            root.refresh(true, false)
        }
    }

    Timer {
        id: probeTimeout
        interval: 45000
        repeat: false
        onTriggered: {
            if (root.isLoading) {
                root.isLoading = false
                root.lastError = "Update check timed out"
            }
        }
    }

    Timer {
        id: startupTimer
        interval: 8000
        repeat: false
        onTriggered: root.refresh(false, true)
    }

    Timer {
        id: pollTimer
        interval: root.checkIntervalMs
        repeat: true
        running: root.started
        onTriggered: root.refresh(false, true)
    }

    Timer {
        interval: 60000
        repeat: true
        running: root.started && root.checkSync
        onTriggered: root.refresh(false, true, true)
    }

    function refresh(forceFetch, allowNotify, syncOnly) {
        if (!started || isLoading) return
        isLoading = true
        probeTimeout.restart()
        reqSeq++

        var args = [
            "python3",
            '"' + probeScript + '"',
            "--threshold-days", String(thresholdDays),
            checkChannel ? "--check-channel" : "--no-check-channel",
            checkSync ? "--check-sync" : "--no-check-sync",
            checkFwupd ? "--check-fwupd" : "--no-check-fwupd"
        ]
        if (syncOnly === true) args.push("--sync-only")
        if (forceFetch === true) args.push("--force")
        if (allowNotify === true && enableNotifications) args.push("--notify")

        // Append a harmless comment token so each invocation has a unique source key.
        var cmd = args.join(" ") + " # " + reqSeq
        probeRunner.connectSource(cmd)
    }

    function runAction(actionName) {
        if (!started) return
        if (actionName !== "reboot") {
            actionRunning = true
        }
        reqSeq++
        var cmd = 'bash "' + actionScript + '" ' + actionName + ' # ' + reqSeq
        actionRunner.connectSource(cmd)
    }

    onThresholdDaysChanged: if (started) refresh(false, false)
    onCheckChannelChanged:  if (started) refresh(false, false)
    onCheckSyncChanged:     if (started) refresh(false, false)
    onCheckFwupdChanged:    if (started) refresh(false, false)

    onExpandedChanged: {
        if (expanded && started && lastChecked === "" && !isLoading) {
            startupTimer.stop()
            refresh(false, false)
        }
    }

    Component.onCompleted: {
        started = true
        startupTimer.start()
    }
}
