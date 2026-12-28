pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services
import qs.modules.nexus.common
import qs.modules.nexus.pages.compositor

PageBase {
    id: root

    readonly property var cfg: IronlandCtl.config
    property var detected: null // name -> {make, model, width, height, ...}, or null before detection finishes
    property string detectStatus: qsTr("Detecting connected monitors…")
    property var tablets: null // [{name, pen, touch}], or null if they can't be listed
    readonly property var tabletSettings: root.cfg?.input_devices ?? {}
    // The connected tablets, and the assigned ones that aren't connected.
    readonly property list<string> tabletNames: {
        if (!root.tablets)
            return [];
        const names = new Set(Object.keys(root.tabletSettings));
        for (const t of root.tablets)
            names.add(t.name);
        return [...names].sort();
    }
    readonly property var arrangementMonitors: {
        const out = [];
        for (const n in (root.detected ?? {})) {
            const d = root.detected[n];
            out.push({
                name: n,
                x: d.x,
                y: d.y,
                width: d.width,
                height: d.height
            });
        }
        return out;
    }
    readonly property string primaryOutputName: {
        const outs = root.cfg?.outputs ?? {};
        for (const n in outs)
            if (outs[n].primary)
                return n;
        return "";
    }

    function describe(name: string): string {
        const detail = root.cfg?.outputs[name];
        if (!detail)
            return qsTr("Auto-placed, extended");
        const parts = [];
        if (detail.primary)
            parts.push(qsTr("Primary"));
        parts.push(detail.refresh_rate ? qsTr("%1 Hz").arg((detail.refresh_rate / 1000).toFixed(3).replace(/\.?0+$/, "")) : qsTr("Auto refresh"));
        if (detail.rotation)
            parts.push(qsTr("Rotated %1°").arg(detail.rotation));
        if (detail.detached_workspaces && root.cfg.workspaces.mode === "combined")
            parts.push(qsTr("Own workspaces"));
        if (detail.mirror_of)
            parts.push(qsTr("Mirrors %1").arg(detail.mirror_of));
        else if (detail.position?.right_of)
            parts.push(qsTr("Right of %1").arg(detail.position.right_of));
        else if (detail.position?.left_of)
            parts.push(qsTr("Left of %1").arg(detail.position.left_of));
        else if (detail.position?.above)
            parts.push(qsTr("Above %1").arg(detail.position.above));
        else if (detail.position?.below)
            parts.push(qsTr("Below %1").arg(detail.position.below));
        else if (detail.position)
            parts.push(qsTr("At (%1, %2)").arg(detail.position.x).arg(detail.position.y));
        return parts.join(" · ");
    }

    // Saves the arrangement after `name` was dropped at (`x`, `y`). Every
    // monitor that isn't placed relative to another one gets its position
    // written down, so the others stay where the map shows them.
    function placeMonitor(name: string, x: int, y: int): void {
        const outs = root.cfg?.outputs ?? {};
        const placed = root.arrangementMonitors.filter(m => {
            const s = outs[m.name];
            return m.name === name || !(s?.mirror_of || s?.position && s.position.x === undefined);
        }).map(m => m.name === name ? {
                name,
                x,
                y
            } : {
                name: m.name,
                x: m.x,
                y: m.y
            });
        const minX = Math.min(0, ...placed.map(p => p.x));
        const minY = Math.min(0, ...placed.map(p => p.y));
        for (const p of placed) {
            p.x -= minX;
            p.y -= minY;
        }
        // The map is refreshed once the compositor applied it (see
        // onCfgChanged); only a failed edit has to put the tile back.
        IronlandCtl.outputsArrange(placed, ok => {
            if (!ok)
                root.runDetect();
        });
    }

    function displayName(name: string): string {
        const detail = root.detected?.[name];
        if (!detail)
            return name;
        if (!detail.make && !detail.model)
            return `${name} — ${detail.width}×${detail.height}`;
        return `${name} — ${detail.make} ${detail.model} (${detail.width}×${detail.height})`;
    }

    function describeTablet(name: string): string {
        const tablet = root.tablets?.find(t => t.name === name);
        if (!tablet)
            return qsTr("Not connected");
        if (tablet.pen && tablet.touch)
            return qsTr("Pen and touch");
        return tablet.pen ? qsTr("Pen") : qsTr("Touch");
    }

    function runDetect(): void {
        IronlandCtl.detectTablets(tablets => root.tablets = tablets);
        root.detectStatus = qsTr("Detecting connected monitors…");
        IronlandCtl.detectOutputs(outputs => {
            if (!outputs) {
                root.detected = {};
                root.detectStatus = qsTr("Automatic detection unavailable. You can still add a connector manually below.");
                return;
            }
            const byName = {};
            for (const o of outputs)
                byName[o.name] = o;
            root.detected = byName;
            root.detectStatus = qsTr("%1 connected monitor(s) detected.").arg(outputs.length);
        });
    }

    title: qsTr("Displays")

    // Monitors may have moved or been turned; the compositor needs a moment
    // to notice the change.
    onCfgChanged: redetect.restart()

    Component.onCompleted: root.runDetect()

    ColumnLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        width: root.cappedWidth
        spacing: Tokens.spacing.extraSmall / 2

        Timer {
            id: redetect

            interval: 800
            onTriggered: root.runDetect()
        }

        CompositorError {}

        SectionHeader {
            first: true
            text: qsTr("Arrangement")
            visible: arrangement.visible
        }

        StyledText {
            Layout.fillWidth: true
            Layout.bottomMargin: Tokens.spacing.small
            visible: arrangement.visible
            text: qsTr("Drag a monitor to reposition it — edges snap to its neighbours.")
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.label.small
            wrapMode: Text.WordWrap
        }

        MonitorArrangement {
            id: arrangement

            Layout.fillWidth: true
            Layout.bottomMargin: Tokens.spacing.medium
            visible: root.arrangementMonitors.length > 0
            monitors: root.arrangementMonitors
            primaryName: root.primaryOutputName
            onPlaced: (name, x, y) => root.placeMonitor(name, x, y)
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Tokens.spacing.small
            spacing: Tokens.spacing.medium

            StyledText {
                Layout.fillWidth: true
                text: root.detectStatus
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.label.small
                wrapMode: Text.WordWrap
            }

            IconButton {
                icon: "refresh"
                type: IconButton.Tonal
                onClicked: root.runDetect()
            }
        }

        Repeater {
            id: rows

            model: {
                const names = new Set(Object.keys(root.cfg?.outputs ?? {}));
                for (const n in (root.detected ?? {}))
                    names.add(n);
                return [...names].sort();
            }

            NavRow {
                required property string modelData
                required property int index

                first: index === 0
                last: index === rows.count - 1
                icon: "monitor"
                text: root.displayName(modelData)
                subtext: root.describe(modelData)
                onClicked: {
                    root.nState.selectedOutputName = modelData;
                    root.nState.openSubPage(1);
                }
            }
        }

        ConnectedRect {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.medium
            first: true
            last: true
            visible: rows.count === 0
            implicitHeight: emptyLabel.implicitHeight + Tokens.padding.large * 2

            StyledText {
                id: emptyLabel

                anchors.centerIn: parent
                text: qsTr("No monitors detected or configured yet")
                color: Colours.palette.m3outlineVariant
                font: Tokens.font.body.small
            }
        }

        SectionHeader {
            text: qsTr("Pen and touch")
            visible: tabletRows.count > 0
        }

        StyledText {
            Layout.fillWidth: true
            Layout.bottomMargin: Tokens.spacing.small
            visible: tabletRows.count > 0
            text: qsTr("The monitor each tablet or touchscreen points at. Automatic picks the one of the same physical size.")
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.label.small
            wrapMode: Text.WordWrap
        }

        Repeater {
            id: tabletRows

            model: root.tabletNames

            ColumnLayout {
                id: tabletRow

                required property string modelData
                required property int index
                readonly property var settings: root.tabletSettings[modelData] ?? null
                readonly property string assigned: settings?.output ?? ""

                Layout.fillWidth: true
                spacing: Tokens.spacing.extraSmall / 2
                z: targetRow.z + rotationRow.z

                SelectRow {
                    id: targetRow

                    first: tabletRow.index === 0
                    label: tabletRow.modelData
                    subtext: root.describeTablet(tabletRow.modelData)
                    menuItems: targets.instances
                    active: targets.instances.find(i => i.modelData === tabletRow.assigned) ?? null
                    onSelected: item => {
                        const output = (item as TargetItem).modelData;
                        IronlandCtl.tabletsSet(tabletRow.modelData, output ? ["--output", output] : ["--auto-output"], () => {});
                    }

                    Variants {
                        id: targets

                        // "" is automatic. An unplugged assigned monitor stays listed.
                        model: [...new Set(["", ...Object.keys(root.detected ?? {}).sort(), tabletRow.assigned])]

                        TargetItem {}
                    }
                }

                RotationRow {
                    id: rotationRow

                    last: tabletRow.index === tabletRows.count - 1
                    label: qsTr("Input rotation")
                    subtext: qsTr("Added to the monitor's rotation")
                    degrees: tabletRow.settings?.rotation ?? 0
                    onRotated: degrees => IronlandCtl.tabletsSet(tabletRow.modelData, ["--rotation", String(degrees)], () => {})
                }
            }
        }

        ToggleRow {
            Layout.topMargin: Tokens.spacing.medium
            first: true
            last: true
            visible: tabletRows.count > 0
            text: qsTr("Return cursor after using the pen")
            subtext: qsTr("Once the pen is lifted away, the cursor goes back to where it was")
            checked: root.cfg?.cursor.return_after_pen ?? false
            onToggled: IronlandCtl.setValue("cursor.return_after_pen", checked ? "true" : "false")
        }

        SectionHeader {
            text: qsTr("Colour")
        }

        NavRow {
            first: true
            last: true
            icon: "nightlight"
            text: qsTr("Night mode")
            subtext: NightMode.active ? qsTr("On") : (GlobalConfig.nightMode.scheduled ? qsTr("Scheduled, %1 to %2").arg(GlobalConfig.nightMode.startTime).arg(GlobalConfig.nightMode.endTime) : qsTr("Off"))
            onClicked: root.nState.openSubPage(2)
        }

        SectionHeader {
            text: qsTr("Focus")
        }

        NavRow {
            first: true
            last: true
            icon: "movie"
            text: qsTr("Cinema mode")
            subtext: !CinemaMode.available ? qsTr("Not supported by the compositor") : CinemaMode.enabled ? (CinemaMode.glow ? qsTr("On, with glow") : qsTr("On")) : qsTr("Off")
            onClicked: root.nState.openSubPage(3)
        }

        SectionHeader {
            text: qsTr("Add manually")
        }

        TextFieldRow {
            id: addField

            first: true
            last: true
            label: qsTr("Connector name")
            placeholderText: qsTr("e.g. eDP-1 or HDMI-A-1")
            onEditingFinished: v => {
                if (!v)
                    return;
                IronlandCtl.outputsSet(v, [], () => addField.clear());
            }
        }
    }

    component TargetItem: MenuItem {
        required property string modelData

        text: modelData ? root.displayName(modelData) : qsTr("Automatic")
        activeText: modelData || qsTr("Automatic")
    }
}
