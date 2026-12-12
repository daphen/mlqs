import QtQuick

// Wipes `content` away with three straight bands sweeping bottom-left -> top-right as `progress` goes 0 -> 1.
//   WaveWipe { anchors.fill: parent; content: card; progress: p }
Item {
    id: root
    required property Item content
    property real progress: 0
    property color band0: Theme.surface2
    property color band1: Qt.darker(Theme.orange, 1.7)
    property color band2: Theme.orange

    ShaderEffectSource {
        id: snap
        sourceItem: root.content
        hideSource: root.progress > 0
        live: true
        visible: false
    }

    ShaderEffect {
        anchors.fill: parent
        visible: root.progress > 0
        property var source: snap
        property vector2d itemSize: Qt.vector2d(width, height)
        property real progress: root.progress
        property color band0: root.band0
        property color band1: root.band1
        property color band2: root.band2
        fragmentShader: Qt.resolvedUrl("wave-wipe.3.frag.qsb")
    }
}
