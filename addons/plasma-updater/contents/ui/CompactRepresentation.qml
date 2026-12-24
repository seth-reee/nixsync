import QtQuick
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami

Item {
    id: compactRoot

    readonly property bool showBadge: root.overall !== "ok"
    readonly property color badgeColor: {
        if (root.overall === "error") return Kirigami.Theme.negativeTextColor
        if (root.overall === "reboot") return Kirigami.Theme.neutralTextColor
        return Kirigami.Theme.highlightColor
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        onClicked: root.expanded = !root.expanded
    }

    Kirigami.Icon {
        id: trayIcon
        anchors.centerIn: parent
        width: Math.min(parent.width, parent.height)
        height: width
        source: Plasmoid.icon
        active: mouseArea.containsMouse
    }

    // Subtle status indicator dot in the bottom-right corner when action is needed.
    Rectangle {
        visible: compactRoot.showBadge
        width: Math.max(7, Math.round(trayIcon.width * 0.34))
        height: width
        radius: width / 2
        color: compactRoot.badgeColor
        border.width: 1
        border.color: Kirigami.Theme.backgroundColor
        anchors.right: trayIcon.right
        anchors.bottom: trayIcon.bottom
    }
}
