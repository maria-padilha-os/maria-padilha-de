import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Caelestia.Config
import Caelestia.I18n
import qs.components
import qs.components.controls
import qs.services

// Virtualized message stack. Historical messages use a lightweight Markdown
// text delegate; only the current assistant answer gets the rich code/copy
// renderer. ListView only instantiates the rows near the viewport.
Item {
    id: root

    required property var messages
    property real fontScale: 0.92
    property bool follow: true
    property bool positioning: false
    property string sessionKey: ""
    property real lastContentY: 0
    property real prependY: 0
    property real prependHeight: 0
    property int prependIndex: -1
    property bool holdingPosition: false
    property string highlightId: ""
    property int searchIndex: -1

    readonly property ListView view: list
    readonly property real maxY: Math.max(0, list.contentHeight - list.height)
    readonly property bool atBottom: list.contentY >= maxY - 2
    readonly property bool atTop: list.atYBeginning
    readonly property bool jumpVisible: jumpButton.visible

    signal copyRequested(string text)
    signal expandRequested(string id)

    // Own the wheel at the transcript level. Relying on the ListView or on a
    // delegate TextEdit to forward it made scrolling depend on what was under
    // the pointer.
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        grabPermissions: PointerHandler.CanTakeOverFromAnything
        onWheel: event => root.wheelScroll(event)
    }

    function clampBottom(): void {
        const max = Math.max(0, list.contentHeight - list.height);
        if (list.contentY > max)
            list.contentY = max;
        else if (list.contentY < 0)
            list.contentY = 0;
    }

    function lastVisibleIndex(): int {
        for (let index = root.messages.length - 1; index >= 0; index--) {
            if (String(root.messages[index].text || "").trim().length > 0)
                return index;
        }
        return Math.max(0, list.count - 1);
    }

    function clampOverflow(): void {
        if (list.count === 0 || root.holdingPosition)
            return;
        const max = Math.max(0, list.contentHeight - list.height);
        if (list.contentY > max + 1)
            list.contentY = max;
    }

    function ensureVisible(): void {
        if (list.count === 0)
            return;
        // A stale estimated contentHeight can leave contentY past every row.
        // If no delegate is visible, fall back to positioning the last item.
        if (list.indexAt(0, 0) < 0)
            list.positionViewAtIndex(root.lastVisibleIndex(), ListView.End);
    }

    function forceEnd(): void {
        if (list.count === 0)
            return;
        // Let ListView place the end using its actual delegates. Setting
        // contentY from the estimated contentHeight can point the viewport at
        // empty space even though no row is visible there.
        list.positionViewAtEnd();
        list.forceLayout();
    }

    function scrollToBottom(): void {
        if (!root.follow)
            return;
        root.positioning = true;
        root.forceEnd();
        settle.restart();
    }

    Timer {
        id: settle

        interval: 220
        repeat: false
        onTriggered: {
            if (root.follow) {
                root.forceEnd();
                root.ensureVisible();
            }
        }
    }

    Timer {
        id: chase

        interval: 80
        repeat: false
        onTriggered: {
            if (!root.follow)
                return;
            root.forceEnd();
        }
    }

    Timer {
        id: slowSettle

        interval: 900
        repeat: false
        onTriggered: {
            if (root.follow) {
                root.forceEnd();
                root.ensureVisible();
            }
            root.positioning = false;
        }
    }

    function scheduleFollow(): void {
        if (!root.follow)
            return;
        Qt.callLater(() => root.scrollToBottom());
        slowSettle.restart();
    }

    function breakFollow(): void {
        root.follow = false;
    }

    function find(text, forward, restart): bool {
        const query = String(text || "").trim().toLowerCase();
        if (query.length === 0) {
            root.highlightId = "";
            root.searchIndex = -1;
            return false;
        }
        if (restart)
            root.searchIndex = -1;
        const count = root.messages.length;
        for (let step = 0; step < count; step++) {
            const index = root.searchIndex < 0
                ? (forward ? step : count - 1 - step)
                : (root.searchIndex + (forward ? step + 1 : -(step + 1)) + count * 2) % count;
            if (String(root.messages[index].text || "").toLowerCase().indexOf(query) !== -1) {
                root.searchIndex = index;
                root.highlightId = String(root.messages[index].id || "");
                root.follow = false;
                list.positionViewAtIndex(index, ListView.Center);
                return true;
            }
        }
        root.highlightId = "";
        return false;
    }

    function wheelScroll(event): void {
        const delta = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y * 0.6;
        if (delta > 0)
            root.breakFollow();
        list.contentY = Math.max(0, Math.min(list.contentY - delta, root.maxY));
        event.accepted = true;
    }

    function beginPrepend(): void {
        root.holdingPosition = true;
        root.follow = false;
        settle.stop();
        slowSettle.stop();
        chase.stop();
    }

    function preserveIndex(index: int): void {
        root.holdingPosition = true;
        if (index < 0)
            return;
        root.prependIndex = index;
        Qt.callLater(() => {
            if (root.prependIndex >= 0 && root.prependIndex < list.count)
                list.positionViewAtIndex(root.prependIndex, ListView.Beginning);
        });
        prependTimer.restart();
    }

    function restorePrepend(oldY: real, oldHeight: real): void {
        root.prependY = oldY;
        root.prependIndex = -1;
        root.prependHeight = oldHeight;
        const apply = () => {
            const delta = list.contentHeight - oldHeight;
            if (delta > 0)
                list.contentY = oldY + delta;
        };
        Qt.callLater(apply);
        prependTimer.restart();
    }

    Timer {
        id: prependTimer

        interval: 360
        repeat: false
        onTriggered: {
            if (root.prependIndex >= 0 && root.prependIndex < list.count)
                list.positionViewAtIndex(root.prependIndex, ListView.Beginning);
            root.prependIndex = -1;
            root.holdingPosition = false;
        }
    }

    onSessionKeyChanged: {
        root.follow = true;
        root.scheduleFollow();
    }
    Component.onCompleted: root.scheduleFollow()

    ListView {
        id: list

        anchors.fill: parent
        clip: true
        spacing: Tokens.spacing.small
        boundsBehavior: Flickable.StopAtBounds
        maximumFlickVelocity: 3000
        flickableDirection: Flickable.VerticalFlick
        interactive: true
        activeFocusOnTab: true
        model: root.messages
        cacheBuffer: 120

        Keys.onPressed: event => {
            if (event.key === Qt.Key_PageUp) {
                list.contentY = Math.max(0, list.contentY - list.height * 0.8);
                event.accepted = true;
            } else if (event.key === Qt.Key_PageDown) {
                list.contentY = Math.min(root.maxY, list.contentY + list.height * 0.8);
                event.accepted = true;
            } else if (event.key === Qt.Key_Home) {
                list.contentY = 0;
                event.accepted = true;
            } else if (event.key === Qt.Key_End) {
                root.follow = true;
                root.scrollToBottom();
                event.accepted = true;
            }
        }

        StyledScrollBar.vertical: StyledScrollBar {
            flickable: list
            policy: ScrollBar.AlwaysOn
            implicitWidth: Tokens.padding.small
        }

        delegate: Item {
            id: row

            required property var modelData

            readonly property bool fromUser: modelData.role === "user"
            readonly property bool rich: {
                Assistant.messageRevision;
                return !fromUser && modelData.rich === true;
            }
            readonly property string bodyText: {
                Assistant.messageRevision;
                return String(modelData.text || "");
            }
            readonly property bool canExpand: !fromUser && !rich && bodyText.indexOf("```") >= 0
            readonly property bool highlighted: modelData.id !== undefined && String(modelData.id) === root.highlightId

            width: list.width
            height: bodyText.trim().length === 0 ? 0 : bubble.height

            StyledRect {
                id: bubble

                width: row.width
                height: (row.rich ? richLoader.height : plainBody.implicitHeight) + Tokens.padding.medium * 2
                radius: Tokens.rounding.medium
                color: row.fromUser ? Colours.palette.m3secondaryContainer : Colours.tPalette.m3surfaceContainerHigh
                border.width: row.highlighted ? 2 : 0
                border.color: Colours.palette.m3primary

                HoverHandler {
                    id: bubbleHover
                }

                TextEdit {
                    id: plainBody

                    x: Tokens.padding.medium
                    y: Tokens.padding.medium
                    width: bubble.width - Tokens.padding.medium * 2
                    height: implicitHeight
                    visible: !row.rich
                    readOnly: true
                    selectByMouse: true
                    persistentSelection: true
                    font: Tokens.font.body.builders.small.scale(root.fontScale).build()
                    text: row.bodyText
                    wrapMode: TextEdit.Wrap
                    textFormat: row.fromUser ? TextEdit.PlainText : TextEdit.MarkdownText
                    color: row.fromUser ? Colours.palette.m3onSecondaryContainer : Colours.palette.m3onSurface
                    selectionColor: Colours.palette.m3primary
                    selectedTextColor: Colours.palette.m3onPrimary
                }

                Loader {
                    id: richLoader

                    x: Tokens.padding.medium
                    y: Tokens.padding.medium
                    width: bubble.width - Tokens.padding.medium * 2
                    height: item ? item.implicitHeight : 0
                    active: row.rich
                    visible: row.rich

                    sourceComponent: Component {
                        MarkdownBody {
                            width: richLoader.width
                            text: row.bodyText
                            streaming: {
                                Assistant.messageRevision;
                                return row.modelData.streaming === true;
                            }
                            fontScale: root.fontScale
                            allowPrivileged: !row.fromUser

                            onCopyRequested: text => root.copyRequested(text)
                        }
                    }
                }

                IconButton {
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.margins: 4
                    z: 3
                    visible: row.canExpand
                    icon: "code"
                    accessibleName: Tr.tr("Abrir código executável")
                    onClicked: root.expandRequested(row.modelData.id)
                }

                Item {
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    anchors.margins: 4
                    implicitWidth: 22
                    implicitHeight: 22
                    z: 2
                    visible: bubbleHover.hovered && row.bodyText.length > 0

                    Accessible.role: Accessible.Button
                    Accessible.name: Tr.tr("Copy message")
                    Accessible.onPressAction: root.copyRequested(row.bodyText)

                    StyledRect {
                        anchors.fill: parent
                        radius: Tokens.rounding.full
                        color: copyMouse.containsMouse ? Qt.alpha(Colours.palette.m3onSurface, copyMouse.pressed ? 0.2 : 0.12) : "transparent"
                    }

                    MaterialIcon {
                        anchors.centerIn: parent
                        text: "content_copy"
                        color: Colours.palette.m3onSurface
                        fontStyle: Tokens.font.icon.small
                    }

                    MouseArea {
                        id: copyMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.copyRequested(row.bodyText)
                    }
                }
            }
        }

        onCountChanged: root.scheduleFollow()
        onContentHeightChanged: {
            root.clampOverflow();
            if (root.follow)
                chase.restart();
        }
        onMovementStarted: {
            if (!root.positioning)
                root.breakFollow();
        }
        onMovementEnded: {
            if (!root.positioning)
                root.follow = root.atBottom;
        }
        onContentYChanged: {
            if (!root.holdingPosition)
                root.clampOverflow();
            const y = list.contentY;
            root.lastContentY = y;
            if (root.holdingPosition || root.positioning)
                return;
            // contentY also jumps while ListView recalculates heights and
            // delegates. That is not a user scroll: wheel/drag explicitly call
            // breakFollow(), so follow must survive layout churn here.
            if (root.atBottom)
                root.follow = true;
        }
    }

    IconButton {
        id: jumpButton
        objectName: "scrollToBottomButton"
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Tokens.padding.medium
        z: 2
        visible: !root.follow && root.maxY > 1
        icon: "arrow_downward"
        type: IconButton.Filled
        isRound: true
        accessibleName: Tr.tr("Scroll to bottom")

        onClicked: {
            root.follow = true;
            root.scrollToBottom();
        }
    }

    IconButton {
        id: topButton
        objectName: "scrollToTopButton"
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.padding.medium
        z: 2
        visible: list.contentY > 4
        icon: "arrow_upward"
        type: IconButton.Filled
        isRound: true
        accessibleName: Tr.tr("Scroll to top")

        onClicked: {
            root.follow = false;
            list.contentY = 0;
            list.forceActiveFocus();
        }
    }
}
