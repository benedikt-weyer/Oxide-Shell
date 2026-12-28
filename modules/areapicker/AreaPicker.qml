pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.components.containers
import qs.components.misc
import qs.services

Scope {
    id: scope

    function open(freeze: bool, clipboardOnly: bool): void {
        // Still waiting for a permission that was denied, start over
        if (root.activeAsync && !root.allowed)
            root.activeAsync = false;

        root.freeze = freeze;
        root.clipboardOnly = clipboardOnly;
        root.closing = false;
        if (!root.activeAsync)
            root.allowed = false;
        root.activeAsync = true;
    }

    // A denied capture isn't reported to QML, it just never delivers anything
    Timer {
        running: root.activeAsync && !root.allowed
        interval: 60000
        onTriggered: root.activeAsync = false
    }

    LazyLoader {
        id: root

        property bool freeze
        property bool closing
        property bool clipboardOnly
        // Whether the compositor has let us capture the screen, see Picker.ready
        property bool allowed

        Variants {
            model: Screens.screens

            StyledWindow {
                id: win

                required property ShellScreen modelData

                screen: modelData
                name: "area-picker"
                WlrLayershell.exclusionMode: ExclusionMode.Ignore
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.keyboardFocus: root.closing || !picker.ready ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
                mask: root.closing || !picker.ready ? empty : null

                anchors.top: true
                anchors.bottom: true
                anchors.left: true
                anchors.right: true

                Region {
                    id: empty
                }

                Picker {
                    id: picker

                    loader: root
                    screen: win.modelData
                }
            }
        }
    }

    IpcHandler {
        function open(): void {
            scope.open(false, false);
        }

        function openFreeze(): void {
            scope.open(true, false);
        }

        function openClip(): void {
            scope.open(false, true);
        }

        function openFreezeClip(): void {
            scope.open(true, true);
        }

        target: "picker"
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "screenshot"
        description: "Open screenshot tool"
        onPressed: scope.open(false, false)
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "screenshotFreeze"
        description: "Open screenshot tool (freeze mode)"
        onPressed: scope.open(true, false)
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "screenshotClip"
        description: "Open screenshot tool (clipboard)"
        onPressed: scope.open(false, true)
    }

    // qmllint disable unresolved-type
    CustomShortcut {
        // qmllint enable unresolved-type
        name: "screenshotFreezeClip"
        description: "Open screenshot tool (freeze mode, clipboard)"
        onPressed: scope.open(true, true)
    }
}
