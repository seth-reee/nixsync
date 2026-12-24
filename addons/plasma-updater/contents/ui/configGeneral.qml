import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    property int cfg_thresholdDays: 3
    property int cfg_checkIntervalHours: 6
    property bool cfg_checkChannel: true
    property bool cfg_checkSync: true
    property bool cfg_checkFwupd: true
    property bool cfg_enableNotifications: true
    property bool cfg_alwaysShowInTray: false

    Kirigami.Separator {
        Kirigami.FormData.label: "NixOS Channel"
        Kirigami.FormData.isSection: true
    }

    RowLayout {
        Kirigami.FormData.label: "Notify after:"
        spacing: Kirigami.Units.smallSpacing

        QQC2.SpinBox {
            from: 0
            to: 60
            value: cfg_thresholdDays
            onValueModified: cfg_thresholdDays = value
        }

        QQC2.Label {
            text: cfg_thresholdDays === 0
                ? "days (any new channel build)"
                : (cfg_thresholdDays === 1 ? "day behind" : "days behind")
        }
    }

    QQC2.ComboBox {
        Kirigami.FormData.label: "Check interval:"
        model: [
            { text: "Every hour",     value: 1  },
            { text: "Every 3 hours",  value: 3  },
            { text: "Every 6 hours",  value: 6  },
            { text: "Every 12 hours", value: 12 },
            { text: "Once a day",     value: 24 },
        ]
        textRole: "text"
        currentIndex: {
            var v = cfg_checkIntervalHours
            for (var i = 0; i < model.length; i++) {
                if (model[i].value === v) return i
            }
            return 2
        }
        onActivated: cfg_checkIntervalHours = model[currentIndex].value
    }

    Kirigami.Separator {
        Kirigami.FormData.label: "Monitored Sources"
        Kirigami.FormData.isSection: true
    }

    ColumnLayout {
        Kirigami.FormData.label: "Include:"
        spacing: 4

        QQC2.CheckBox {
            text: "NixOS channel updates"
            checked: cfg_checkChannel
            onToggled: cfg_checkChannel = checked
        }

        QQC2.CheckBox {
            text: "Configuration sync health (nixos-sync)"
            checked: cfg_checkSync
            onToggled: cfg_checkSync = checked
        }

        QQC2.CheckBox {
            text: "Firmware updates (fwupd)"
            checked: cfg_checkFwupd
            onToggled: cfg_checkFwupd = checked
        }
    }

    Kirigami.Separator {
        Kirigami.FormData.label: "Behavior"
        Kirigami.FormData.isSection: true
    }

    QQC2.CheckBox {
        Kirigami.FormData.label: "Notifications:"
        text: "Show desktop notifications on new updates, reboot, or sync failure"
        checked: cfg_enableNotifications
        onToggled: cfg_enableNotifications = checked
    }

    QQC2.CheckBox {
        Kirigami.FormData.label: "System tray:"
        text: "Always show icon (even when up to date)"
        checked: cfg_alwaysShowInTray
        onToggled: cfg_alwaysShowInTray = checked
    }
}
