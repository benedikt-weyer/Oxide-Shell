import QtQuick
import Quickshell
import qs.components.controls
import qs.modules.nexus.common

// Picks a clockwise rotation in steps of 90 degrees.
SelectRow {
    id: root

    property int degrees

    signal rotated(degrees: int)

    active: items.instances.find(i => i.degrees === root.degrees) ?? null
    menuItems: items.instances
    onSelected: item => root.rotated((item as RotationItem).degrees)

    Variants {
        id: items

        model: [0, 90, 180, 270]

        RotationItem {}
    }

    component RotationItem: MenuItem {
        required property int modelData
        readonly property int degrees: modelData

        text: degrees === 0 ? qsTr("Not rotated") : degrees === 90 ? qsTr("90° clockwise") : degrees === 180 ? qsTr("180°") : qsTr("90° counter-clockwise")
    }
}
