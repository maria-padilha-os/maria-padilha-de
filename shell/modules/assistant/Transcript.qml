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
    property int pinAttempts: 0
    property string highlightId: ""
    property int searchIndex: -1

    ListModel {
        id: messageModel
    }

    function rowFor(message): var {
        return {
            msgId: String(message.id || ""),
            msgRole: String(message.role || ""),
            msgText: String(message.text || ""),
            msgRich: message.rich === true,
            msgStreaming: message.streaming === true
        };
    }

    function updateRow(index, message): void {
        const incoming = rowFor(message);
        const current = messageModel.get(index);
        if (current.msgId !== incoming.msgId)
            messageModel.setProperty(index, "msgId", incoming.msgId);
        if (current.msgRole !== incoming.msgRole)
            messageModel.setProperty(index, "msgRole", incoming.msgRole);
        if (current.msgText !== incoming.msgText)
            messageModel.setProperty(index, "msgText", incoming.msgText);
        if (current.msgRich !== incoming.msgRich)
            messageModel.setProperty(index, "msgRich", incoming.msgRich);
        if (current.msgStreaming !== incoming.msgStreaming)
            messageModel.setProperty(index, "msgStreaming", incoming.msgStreaming);
    }

    function appendRows(messages): void {
        for (let i = 0; i < messages.length; ++i)
            messageModel.append(rowFor(messages[i]));
    }

    function syncMessageModel(): void {
        // Keep the streaming assistant placeholder in the model. Dropping it
        // used to change the row count on the first token, which rebuilt every
        // row, reset the scroll position and made the transcript jump.
        const next = (root.messages || []).filter(message => {
            const text = String(message.text || "").trim();
            return text.length > 0 || (message.role === "assistant" && message.streaming === true);
        });

        if (messageModel.count === 0) {
            appendRows(next);
            return;
        }

        if (next.length < messageModel.count) {
            messageModel.clear();
            appendRows(next);
            return;
        }

        const firstId = String(next[0].id || "");
        if (messageModel.get(0).msgId !== firstId) {
            // Older-history pages are inserted before the existing model.
            let anchor = -1;
            for (let i = 0; i < next.length; ++i) {
                if (String(next[i].id || "") === messageModel.get(0).msgId) {
                    anchor = i;
                    break;
                }
            }
            if (anchor > 0) {
                for (let i = anchor - 1; i >= 0; --i)
                    messageModel.insert(0, rowFor(next[i]));
            } else {
                messageModel.clear();
                appendRows(next);
                return;
            }
        }

        const common = Math.min(messageModel.count, next.length);
        for (let i = 0; i < common; ++i)
            updateRow(i, next[i]);
        for (let i = common; i < next.length; ++i)
            messageModel.append(rowFor(next[i]));
    }

    readonly property ListView view: list
    readonly property int modelCount: messageModel.count
    readonly property real maxY: Math.max(0, list.contentHeight - list.height)
    readonly property bool atBottom: list.contentY >= maxY - 2
    readonly property bool atTop: list.atYBeginning
    readonly property bool jumpVisible: jumpButton.visible
    readonly property string accessibleLabel: Tr.tr("Conversation")

    signal copyRequested(string text)
    signal expandRequested(string id)
    signal actionsRequested(string id, string role, string text)

    // The message TextEdits consume wheel events, so route the gesture to the
    // ListView through its native flick physics instead of assigning contentY
    // for every event.
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const delta = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y;
            if (delta === 0)
                return;
            if (delta > 0)
                root.breakFollow();
            // Positive wheel delta means scroll up; Flickable velocity has the
            // opposite sign to contentY movement.
            list.flick(0, -delta * 12);
            event.accepted = true;
        }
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
        list.cancelFlick();
        list.positionViewAtEnd();
        list.forceLayout();
    }

    function startPinRetry(): void {
        if (!root.follow || root.holdingPosition || Assistant.streaming)
            return;
        root.pinAttempts = 5;
        pinRetry.restart();
    }

    Timer {
        id: pinRetry

        interval: 70
        repeat: true
        onTriggered: {
            if (!root.follow || root.atBottom || root.pinAttempts <= 0) {
                pinRetry.stop();
                return;
            }
            root.pinAttempts--;
            root.forceEnd();
        }
    }

    function pinBottom(): void {
        if (!root.follow || root.holdingPosition)
            return;
        // Do not assign contentY from contentHeight: ListView's estimate can
        // be larger than the instantiated rows and leaves a blank viewport.
        list.positionViewAtEnd();
    }

    function scrollToBottom(): void {
        if (!root.follow)
            return;
        root.positioning = true;
        root.forceEnd();
        followTick.restart();
        root.startPinRetry();
        Qt.callLater(() => {
            root.pinBottom();
            root.positioning = false;
        });
    }

    Timer {
        id: followTick

        interval: 80
        repeat: false
        onTriggered: root.pinBottom()
    }

    function scheduleFollow(): void {
        if (!root.follow)
            return;
        followTick.restart();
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

    function beginPrepend(): void {
        root.holdingPosition = true;
        root.follow = false;
        followTick.stop();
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
        root.startPinRetry();
    }
    onMessagesChanged: root.syncMessageModel()
    Component.onCompleted: {
        root.syncMessageModel();
        root.scheduleFollow();
    }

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
        model: messageModel
        cacheBuffer: 600
        Accessible.role: Accessible.List
        Accessible.name: root.accessibleLabel
        reuseItems: true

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

            required property string msgId
            required property string msgRole
            required property string msgText
            required property bool msgRich
            required property bool msgStreaming

            readonly property bool fromUser: msgRole === "user"
            readonly property bool rich: !fromUser && msgRich && !msgStreaming
            readonly property string bodyText: msgText
            readonly property bool canExpand: !fromUser && !rich && !msgStreaming && bodyText.indexOf("```") >= 0
            readonly property bool highlighted: msgId !== "" && msgId === root.highlightId

            Accessible.role: Accessible.ListItem
            Accessible.name: (fromUser ? Tr.tr("You") : Tr.tr("Assistant")) + ": " + bodyText

            width: list.width
            height: bodyText.trim().length === 0 ? 0 : bubble.height

            StyledRect {
                id: bubble

                width: row.width
                height: (row.rich ? richLoader.height : plainBody.implicitHeight) + Tokens.padding.medium * 2
                radius: Tokens.rounding.medium
                visible: row.bodyText.trim().length > 0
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
                            streaming: false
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
                    onClicked: root.expandRequested(row.msgId)
                }

                Item {
                    anchors.bottom: parent.bottom
                    anchors.right: copyAction.left
                    anchors.bottomMargin: 4
                    implicitWidth: 22
                    implicitHeight: 22
                    z: 2
                    visible: bubbleHover.hovered && row.bodyText.length > 0

                    Accessible.role: Accessible.Button
                    Accessible.name: Tr.tr("Message actions")
                    Accessible.onPressAction: root.actionsRequested(row.msgId, row.msgRole, row.bodyText)

                    StyledRect {
                        anchors.fill: parent
                        radius: Tokens.rounding.full
                        color: actionsMouse.containsMouse ? Qt.alpha(Colours.palette.m3onSurface, actionsMouse.pressed ? 0.2 : 0.12) : "transparent"
                    }

                    MaterialIcon {
                        anchors.centerIn: parent
                        text: "more_vert"
                        color: Colours.palette.m3onSurface
                        fontStyle: Tokens.font.icon.small
                    }

                    MouseArea {
                        id: actionsMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.actionsRequested(row.msgId, row.msgRole, row.bodyText)
                    }
                }

                Item {
                    id: copyAction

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

        onCountChanged: {
            root.scheduleFollow();
            if (!Assistant.streaming)
                root.startPinRetry();
        }
        onContentHeightChanged: {
            root.clampOverflow();
            // Do not pin on every streamed token. Content height changes
            // continuously while the answer grows; repositioning on each one
            // caused lag and pulled the viewport while the user was reading.
            if (root.follow && !Assistant.streaming) {
                followTick.restart();
                if (!pinRetry.running)
                    root.startPinRetry();
            }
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
            root.lastContentY = list.contentY;
            if (root.holdingPosition || root.positioning)
                return;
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
