import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.components as PC3
import org.kde.kirigami as Kirigami

Item {
    id: fullRoot
    implicitWidth: 370
    implicitHeight: Math.max(160, contentCol.implicitHeight + 24)
    Layout.minimumWidth: 340
    Layout.minimumHeight: 160
    Layout.preferredWidth: implicitWidth
    Layout.preferredHeight: implicitHeight

    readonly property var ch: root.statusData.channel || null
    readonly property var sync: root.statusData.sync || null
    readonly property var fw: root.statusData.fwupd || null
    readonly property var reboot: root.statusData.reboot || ({})

    // Readable secondary text on any Plasma colour scheme.
    readonly property color secondaryTextColor: Kirigami.ColorUtils.linearInterpolation(
        Kirigami.Theme.textColor, Kirigami.Theme.backgroundColor, 0.35)
    readonly property color cardBgColor: Kirigami.ColorUtils.linearInterpolation(
        Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.06)
    readonly property color cardBorderColor: Kirigami.ColorUtils.linearInterpolation(
        Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.14)

    ColumnLayout {
        id: contentCol
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: 12
        }
        spacing: 10

        // ── Header ─────────────────────────────────────────────────────────
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Kirigami.Icon {
                source: Plasmoid.icon
                Layout.preferredWidth: 20
                Layout.preferredHeight: 20
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                PC3.Label {
                    text: "NixOS Updates"
                    font.bold: true
                    font.pixelSize: 14
                }

                PC3.Label {
                    visible: root.lastChecked !== "" || root.isLoading
                    text: root.isLoading
                        ? "Checking system status…"
                        : ("Last checked " + root.lastChecked)
                    font.pixelSize: 10
                    color: fullRoot.secondaryTextColor
                }
            }

            PC3.ToolButton {
                icon.name: "view-refresh"
                enabled: !root.isLoading
                onClicked: root.refresh(true, false)
                PC3.ToolTip.text: "Check now"
                PC3.ToolTip.visible: hovered
                PC3.ToolTip.delay: 400
            }
        }

        // ── Top-level error ────────────────────────────────────────────────
        PC3.Label {
            visible: root.lastError !== ""
            text: root.lastError
            color: Kirigami.Theme.negativeTextColor
            font.pixelSize: 11
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        // ── Reboot Required Banner ─────────────────────────────────────────
        Rectangle {
            visible: reboot.required === true
            Layout.fillWidth: true
            implicitHeight: rebootCol.implicitHeight + 16
            radius: 6
            color: Qt.rgba(
                Kirigami.Theme.neutralTextColor.r,
                Kirigami.Theme.neutralTextColor.g,
                Kirigami.Theme.neutralTextColor.b,
                0.14
            )
            border.width: 1
            border.color: Qt.rgba(
                Kirigami.Theme.neutralTextColor.r,
                Kirigami.Theme.neutralTextColor.g,
                Kirigami.Theme.neutralTextColor.b,
                0.45
            )

            RowLayout {
                id: rebootCol
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    margins: 10
                }
                spacing: 8

                Kirigami.Icon {
                    source: "system-reboot"
                    Layout.preferredWidth: 20
                    Layout.preferredHeight: 20
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    PC3.Label {
                        text: "Reboot required"
                        font.bold: true
                        font.pixelSize: 12
                    }

                    PC3.Label {
                        text: (reboot.reasons && reboot.reasons.length > 0)
                            ? reboot.reasons.join(" · ")
                            : "System components changed"
                        font.pixelSize: 10
                        color: fullRoot.secondaryTextColor
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }
                }

                PC3.Button {
                    text: "Reboot…"
                    icon.name: "system-reboot"
                    onClicked: root.runAction("reboot")
                }
            }
        }

        // ── NixOS Channel Section ──────────────────────────────────────────
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: channelCol.implicitHeight + 18
            radius: 6
            color: fullRoot.cardBgColor
            border.width: 1
            border.color: fullRoot.cardBorderColor

            ColumnLayout {
                id: channelCol
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 10
                }
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Kirigami.Icon {
                        source: (ch && ch.meets_threshold) ? "update-low" : "update-none"
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                    }

                    PC3.Label {
                        text: ch ? "NixOS Channel" : "NixOS Upgrade"
                        font.bold: true
                        font.pixelSize: 12
                        Layout.fillWidth: true
                    }

                    PC3.Label {
                        text: {
                            if (!ch) return ""
                            if (ch.local_channel_newer) return "Rebuild pending"
                            if (ch.up_to_date) return "Up to date"
                            if (ch.update_available) {
                                var d = Number(ch.days_behind || 0)
                                if (d === 0) return "New build today"
                                return d + (d === 1 ? " day behind" : " days behind")
                            }
                            return ch.error ? "Unavailable" : "Unknown"
                        }
                        font.bold: true
                        font.pixelSize: 11
                        color: {
                            if (!ch) return fullRoot.secondaryTextColor
                            if (ch.meets_threshold) return Kirigami.Theme.neutralTextColor
                            if (ch.up_to_date) return Kirigami.Theme.positiveTextColor
                            return fullRoot.secondaryTextColor
                        }
                    }
                }

                PC3.Label {
                    visible: ch && ch.installed_short !== ""
                    text: {
                        if (!ch) return ""
                        var parts = ["Installed:"]
                        if (ch.installed_date) parts.push(ch.installed_date)
                        parts.push("(" + ch.installed_short + ")")
                        return parts.join(" ")
                    }
                    font.pixelSize: 11
                    color: fullRoot.secondaryTextColor
                    Layout.fillWidth: true
                }

                PC3.Label {
                    visible: ch && ch.upstream_short !== "" && !ch.up_to_date
                    text: {
                        if (!ch) return ""
                        var parts = [ch.channel + ":"]
                        if (ch.upstream_date) parts.push(ch.upstream_date)
                        parts.push("(" + ch.upstream_short + ")")
                        return parts.join(" ")
                    }
                    font.pixelSize: 11
                    color: fullRoot.secondaryTextColor
                    Layout.fillWidth: true
                }

                PC3.Label {
                    visible: ch && ch.error !== ""
                    text: ch ? (ch.stale ? (ch.error + " · cached") : ch.error) : ""
                    font.pixelSize: 10
                    color: (ch && ch.stale) ? fullRoot.secondaryTextColor : Kirigami.Theme.negativeTextColor
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    PC3.Button {
                        text: (ch && ch.meets_threshold) ? "Upgrade NixOS" : "Upgrade Now"
                        icon.name: "system-software-update"
                        enabled: !root.actionRunning
                        highlighted: !!(ch && ch.meets_threshold)
                        onClicked: root.runAction("upgrade")
                    }

                    PC3.ToolButton {
                        visible: !!(ch && ch.compare_url)
                        text: "Compare"
                        icon.name: "internet-web-browser"
                        onClicked: Qt.openUrlExternally(ch.compare_url)
                    }

                    Item { Layout.fillWidth: true }
                }
            }
        }

        // ── nixos-sync Health Section ──────────────────────────────────────
        Rectangle {
            visible: root.checkSync && sync !== null
            Layout.fillWidth: true
            implicitHeight: syncCol.implicitHeight + 18
            radius: 6
            color: fullRoot.cardBgColor
            border.width: 1
            border.color: (sync && sync.failed)
                ? Kirigami.Theme.negativeTextColor
                : fullRoot.cardBorderColor

            ColumnLayout {
                id: syncCol
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 10
                }
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Kirigami.Icon {
                        source: {
                            if (!sync || !sync.enabled) return "emblem-unavailable"
                            if (sync.failed) return "dialog-error"
                            if (sync.syncing) return "view-refresh"
                            return "vcs-normal"
                        }
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                    }

                    PC3.Label {
                        text: "Config Sync (nixos-sync)"
                        font.bold: true
                        font.pixelSize: 12
                        Layout.fillWidth: true
                    }

                    PC3.Label {
                        text: {
                            if (!sync || !sync.enabled) return "Not enrolled"
                            if (sync.syncing) return "Syncing…"
                            if (sync.failed) return "Failed"
                            return "Healthy"
                        }
                        font.bold: true
                        font.pixelSize: 11
                        color: {
                            if (!sync || !sync.enabled) return fullRoot.secondaryTextColor
                            if (sync.failed) return Kirigami.Theme.negativeTextColor
                            if (sync.syncing) return Kirigami.Theme.neutralTextColor
                            return Kirigami.Theme.positiveTextColor
                        }
                    }
                }

                PC3.Label {
                    visible: !!(sync && sync.enabled && sync.last_run)
                    text: "Last run: " + (sync ? sync.last_run : "")
                    font.pixelSize: 10
                    color: fullRoot.secondaryTextColor
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }

                PC3.Label {
                    visible: !!(sync && sync.enabled && sync.next_run)
                    text: "Next check: " + (sync ? sync.next_run : "")
                    font.pixelSize: 10
                    color: fullRoot.secondaryTextColor
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }

                PC3.Label {
                    visible: !!(sync && sync.failed && sync.error_detail)
                    text: sync ? sync.error_detail : ""
                    font.pixelSize: 10
                    color: Kirigami.Theme.negativeTextColor
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }

                RowLayout {
                    visible: !!(sync && sync.enabled)
                    Layout.fillWidth: true
                    spacing: 6

                    PC3.Button {
                        text: "Sync Now"
                        icon.name: "view-refresh"
                        enabled: !root.actionRunning
                        onClicked: root.runAction("sync")
                    }

                    PC3.Button {
                        text: "View Logs"
                        icon.name: "text-x-log"
                        highlighted: !!(sync && sync.failed)
                        enabled: !root.actionRunning
                        onClicked: root.runAction("sync-logs")
                    }

                    Item { Layout.fillWidth: true }
                }
            }
        }

        // ── Firmware (fwupd) Section ───────────────────────────────────────
        Rectangle {
            visible: root.checkFwupd && fw !== null
            Layout.fillWidth: true
            implicitHeight: fwCol.implicitHeight + 18
            radius: 6
            color: fullRoot.cardBgColor
            border.width: 1
            border.color: fullRoot.cardBorderColor

            ColumnLayout {
                id: fwCol
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 10
                }
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Kirigami.Icon {
                        source: (fw && Number(fw.update_count || 0) > 0)
                            ? (fw.has_urgent ? "update-high" : "update-low")
                            : "cpu"
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                    }

                    PC3.Label {
                        text: "Firmware (fwupd)"
                        font.bold: true
                        font.pixelSize: 12
                        Layout.fillWidth: true
                    }

                    PC3.Label {
                        text: {
                            if (!fw || !fw.enabled) return "Not enabled"
                            var n = Number(fw.update_count || 0)
                            if (n > 0) return n + (n === 1 ? " update" : " updates")
                            return fw.error ? "Error" : "Up to date"
                        }
                        font.bold: true
                        font.pixelSize: 11
                        color: {
                            if (!fw || !fw.enabled) return fullRoot.secondaryTextColor
                            if (Number(fw.update_count || 0) > 0) return Kirigami.Theme.neutralTextColor
                            if (fw.error) return Kirigami.Theme.negativeTextColor
                            return Kirigami.Theme.positiveTextColor
                        }
                    }
                }

                PC3.Label {
                    visible: !!(fw && fw.enabled && Number(fw.update_count || 0) === 0 && !fw.error)
                    text: {
                        if (!fw) return ""
                        var d = Number(fw.updatable_devices || 0)
                        return d > 0
                            ? (d + (d === 1 ? " updatable device" : " updatable devices") + " monitored")
                            : "No pending firmware updates"
                    }
                    font.pixelSize: 10
                    color: fullRoot.secondaryTextColor
                    Layout.fillWidth: true
                }

                Repeater {
                    model: (fw && fw.updates) ? fw.updates : []
                    delegate: ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        PC3.Label {
                            text: modelData.device + (modelData.new_version
                                ? ("  " + (modelData.current_version ? (modelData.current_version + " → ") : "") + modelData.new_version)
                                : "")
                            font.pixelSize: 11
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }

                        PC3.Label {
                            visible: !!modelData.summary
                            text: modelData.summary
                            font.pixelSize: 10
                            color: fullRoot.secondaryTextColor
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                        }
                    }
                }

                PC3.Label {
                    visible: !!(fw && fw.error)
                    text: fw ? fw.error : ""
                    font.pixelSize: 10
                    color: Kirigami.Theme.negativeTextColor
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }

                RowLayout {
                    visible: !!(fw && fw.enabled)
                    Layout.fillWidth: true
                    spacing: 6

                    PC3.Button {
                        text: (fw && Number(fw.update_count || 0) > 0) ? "Update Firmware" : "Check Firmware"
                        icon.name: "system-software-update"
                        enabled: !root.actionRunning
                        highlighted: !!(fw && Number(fw.update_count || 0) > 0)
                        onClicked: root.runAction("fwupd")
                    }

                    Item { Layout.fillWidth: true }
                }
            }
        }
    }
}
