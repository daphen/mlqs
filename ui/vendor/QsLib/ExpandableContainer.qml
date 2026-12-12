import QtQuick

Rectangle {
    property bool expanded: false
    property real collapsedHeight: 44
    property real expandedHeight: 430

    height: expanded ? expandedHeight : collapsedHeight
    radius: 24
    clip: true

    Behavior on height {
        NumberAnimation { duration: Motion.move; easing.type: Motion.easeMove }
    }
}
