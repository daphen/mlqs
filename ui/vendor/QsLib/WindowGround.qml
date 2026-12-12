pragma Singleton
import QtQuick

// Cockpit's window ground: bgDim lifted 3% toward fg in dark mode.
QtObject {
    readonly property color pane: Theme.mode === "light" ? "#FDFDFD" : Qt.lighter(Theme.surface0, 1.2)
    readonly property color color: Theme.mode === "dark" ? Qt.tint(Theme.bgDim, Qt.alpha(Theme.fg, 0.03)) : Qt.darker(Theme.bgDim, 1.04)
}
