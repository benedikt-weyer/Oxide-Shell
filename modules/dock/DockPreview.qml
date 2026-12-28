pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import Caelestia.Config
import qs.components
import qs.components.containers
import qs.components.controls
import qs.services
import qs.utils

// What appears above a dock icon the pointer rests on: the app's name, and
// for a running app a row with a live picture of each of its windows. Clicking
// one switches to it, the button in its corner closes it.
//
// The pictures need a compositor with `hyprland-toplevel-export-v1` and the
// user's permission to capture the screen (ironland-compositor asks once per
// session, the first time). Without either the cards show the app's icon.
PopupWindow {
    id: root

    // Widest the popup may get, before the row of windows scrolls.
    required property real maxWidth
    // Whether no popup may be shown right now (e.g. a context menu is open).
    required property bool blocked

    // The DockIcon under the pointer, and the one the popup is shown for
    // (which outlives the former while the pointer travels to the popup).
    property var hovered: null
    property var target: null
    // A window was just closed from here: the popup shrinks, usually away from
    // under the pointer, and stays a while to let it come back for the next.
    property bool shrinking

    readonly property list<Toplevel> windows: target?.group.windows ?? []
    readonly property string appId: target?.group.appId ?? ""
    readonly property string appName: DesktopEntries.heuristicLookup(appId)?.name ?? appId

    readonly property int padding: windows.length > 0 ? contentItem.Tokens.padding.medium : contentItem.Tokens.padding.small
    // Cards get narrower to fit the screen, down to a point.
    readonly property real cardWidth: Math.max(120, Math.min(220, (maxWidth - padding * 2 + row.spacing) / Math.max(1, windows.length) - row.spacing))

    function dismiss(): void {
        openTimer.stop();
        closeTimer.stop();
        shrinking = false;
        target = null;
    }

    onHoveredChanged: {
        if (!hovered) {
            openTimer.stop();
            closeTimer.restart();
        } else if (!blocked) {
            closeTimer.stop();
            // Once open it follows the pointer along the dock at once.
            if (target)
                target = hovered;
            else
                openTimer.restart();
        }
    }
    onBlockedChanged: {
        if (blocked)
            dismiss();
    }
    onWindowsChanged: {
        // The last window was closed from here, and the popup shrunk away
        // from under the pointer.
        if (windows.length === 0 && !hovered)
            dismiss();
    }

    visible: target !== null
    color: "transparent"

    anchor.item: target?.anchorItem ?? null
    anchor.edges: Edges.Top
    anchor.gravity: Edges.Top
    anchor.adjustment: PopupAdjustment.Slide
    // Clear of the dock's background, not just of the icon.
    anchor.margins.top: -(contentItem.Tokens.padding.small + contentItem.Tokens.spacing.small)

    implicitWidth: Math.max(1, Math.ceil(content.implicitWidth + padding * 2))
    implicitHeight: Math.max(1, Math.ceil(content.implicitHeight + padding * 2))

    Timer {
        id: openTimer

        interval: 400
        onTriggered: {
            if (root.hovered && !root.blocked)
                root.target = root.hovered;
        }
    }

    Timer {
        id: closeTimer

        interval: root.shrinking ? 1500 : 250
        onTriggered: {
            if (!root.hovered && !popupHover.hovered)
                root.dismiss();
        }
    }

    StyledRect {
        anchors.fill: parent
        radius: root.windows.length > 0 ? Tokens.rounding.large : Tokens.rounding.medium
        color: Colours.palette.m3surfaceContainerLow

        HoverHandler {
            id: popupHover

            onHoveredChanged: {
                if (hovered)
                    root.shrinking = false;
                else
                    closeTimer.restart();
            }
        }

        ColumnLayout {
            id: content

            anchors.centerIn: parent
            spacing: Tokens.spacing.small

            StyledText {
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: root.windows.length > 0 ? flickable.implicitWidth : root.maxWidth - root.padding * 2
                Layout.leftMargin: Tokens.padding.extraSmall
                Layout.rightMargin: Tokens.padding.extraSmall
                text: root.appName
                elide: Text.ElideRight
            }

            StyledFlickable {
                id: flickable

                visible: root.windows.length > 0
                implicitWidth: Math.min(row.implicitWidth, root.maxWidth - root.padding * 2)
                implicitHeight: row.implicitHeight
                contentWidth: row.implicitWidth
                contentHeight: row.implicitHeight
                flickableDirection: Flickable.HorizontalFlick
                interactive: contentWidth > width
                clip: interactive

                WheelHandler {
                    enabled: flickable.interactive
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: e => {
                        const delta = e.angleDelta.y || e.angleDelta.x;
                        flickable.contentX = Math.max(0, Math.min(flickable.contentWidth - flickable.width, flickable.contentX - delta));
                    }
                }

                Row {
                    id: row

                    spacing: Tokens.spacing.small

                    Repeater {
                        model: ScriptModel {
                            values: [...root.windows]
                        }

                        WindowCard {}
                    }
                }
            }
        }
    }

    component WindowCard: StyledRect {
        id: card

        required property Toplevel modelData

        implicitWidth: root.cardWidth
        implicitHeight: cardLayout.implicitHeight + Tokens.padding.small * 2
        radius: Tokens.rounding.medium
        color: modelData?.activated ? Colours.palette.m3secondaryContainer : Colours.palette.m3surfaceContainerHigh

        StateLayer {
            onClicked: {
                card.modelData?.activate();
                root.dismiss();
            }
        }

        ColumnLayout {
            id: cardLayout

            anchors.fill: parent
            anchors.margins: Tokens.padding.small
            spacing: Tokens.spacing.extraSmall

            RowLayout {
                Layout.fillWidth: true
                spacing: Tokens.spacing.extraSmall

                StyledText {
                    Layout.fillWidth: true
                    text: card.modelData?.title || root.appName
                    color: card.modelData?.activated ? Colours.palette.m3onSecondaryContainer : Colours.palette.m3onSurface
                    elide: Text.ElideRight
                }

                IconButton {
                    type: IconButton.Text
                    icon: "close"
                    font: Tokens.font.icon.small
                    onClicked: {
                        root.shrinking = true;
                        card.modelData?.close();
                    }
                }
            }

            Item {
                id: frame

                Layout.fillWidth: true
                implicitHeight: Math.round(width * 0.6)

                IconImage {
                    anchors.centerIn: parent
                    visible: !picture.hasContent
                    asynchronous: true
                    implicitSize: Math.round(parent.height * 0.5)
                    source: Icons.getAppIcon(root.appId, "image-missing")
                }

                ClippingRectangle {
                    anchors.centerIn: parent
                    implicitWidth: Math.round(picture.width * picture.scale)
                    implicitHeight: Math.round(picture.height * picture.scale)
                    visible: picture.hasContent
                    radius: Tokens.rounding.small
                    color: "transparent"

                    // Drawn at its own size and scaled with mipmaps: scaling
                    // it down directly would turn text into noise.
                    ScreencopyView {
                        id: picture

                        anchors.centerIn: parent
                        width: sourceSize.width
                        height: sourceSize.height
                        scale: hasContent ? Math.min(1, frame.width / width, frame.height / height) : 1
                        captureSource: card.modelData
                        live: true

                        layer.enabled: hasContent
                        layer.smooth: true
                        layer.mipmap: true
                    }
                }
            }
        }
    }
}
