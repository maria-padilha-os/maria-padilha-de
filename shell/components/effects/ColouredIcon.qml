pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Widgets
import Caelestia.Images

IconImage {
    id: root

    required property color colour

    asynchronous: true
    // Tray items that animate (MEGAsync progress frames, for example) replace
    // the pixmap URL on every NewIcon. Without retention the current icon is
    // discarded as soon as the URL changes and the item is blank until the
    // new pixmap loads, which reads as flicker. Keep the previous frame on
    // screen while the replacement loads.
    Component.onCompleted: backer.retainWhileLoading = true

    layer.enabled: true
    layer.effect: Colouriser {
        sourceColor: analyser.dominantColour
        colorizationColor: root.colour
    }

    layer.onEnabledChanged: {
        if (layer.enabled && status === Image.Ready)
            analyser.requestUpdate();
    }

    onStatusChanged: {
        if (layer.enabled && status === Image.Ready)
            analyser.requestUpdate();
    }

    ImageAnalyser {
        id: analyser

        sourceItem: root
    }
}
