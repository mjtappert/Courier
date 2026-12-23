pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import MediaFlo.PluginControls 1.0

// Courier's window: where applied files are uploaded, how to sign in, and what happens after an upload. The upload
// itself runs in courier.py when MediaFlo applies files with Courier chosen beside "Move to" in the main window.
// The components below mirror MediaFlo's own Settings controls, so the window looks like part of MediaFlo.
Rectangle {
    id: root
    implicitWidth: 760
    implicitHeight: 680
    color: windowColor

    readonly property var host: typeof transcoder === "undefined" ? null : transcoder // qmllint disable unqualified
    readonly property var hostTheme: typeof theme === "undefined" ? null : theme // qmllint disable unqualified
    readonly property var hostIcons: typeof icons === "undefined" ? ({}) : icons // qmllint disable unqualified
    readonly property var job: host ? host.state : ({})
    readonly property bool supported: job.canUpload === true
    readonly property var saved: job.pluginSettings || ({})
    readonly property var action: job.uploadAction || ({ name: "", running: false, ok: true, text: "" })
    readonly property bool actionRunning: action.running === true
    readonly property bool wide: width >= 620

    readonly property color windowColor: hostTheme ? hostTheme.window : systemColors.window
    readonly property color textColor: hostTheme ? hostTheme.text : systemColors.windowText
    readonly property color mutedColor: hostTheme ? hostTheme.muted : systemColors.placeholderText
    readonly property color panelColor: hostTheme ? hostTheme.panel : systemColors.base
    readonly property color raisedColor: hostTheme ? hostTheme.raised : systemColors.button
    readonly property color selectedColor: hostTheme ? hostTheme.selected : systemColors.midlight
    readonly property color borderColor: hostTheme ? hostTheme.border : systemColors.mid
    readonly property color accentColor: hostTheme ? hostTheme.accent : systemColors.highlight
    readonly property color accentTextColor: hostTheme ? hostTheme.accentText : systemColors.highlightedText
    readonly property color remoteColor: hostTheme && hostTheme.remote ? hostTheme.remote : "#965ae2"
    readonly property color goodColor: hostTheme && hostTheme.ready ? hostTheme.ready : "#2ea043"
    readonly property color badColor: hostTheme && hostTheme.red ? hostTheme.red : "#d64541"
    readonly property color warnColor: hostTheme && hostTheme.orange ? hostTheme.orange : "#e27d1e"
    readonly property real cornerScale: hostTheme ? hostTheme.corner : 1

    property bool passwordSaved: false
    property bool passphraseSaved: false
    property bool dirty: false
    property bool showAction: false
    property string notice: ""

    // The server browser: what the last "browse" action listed, opened from the folder's Browse button or from
    // "Browse the server" on Courier's button in MediaFlo.
    property bool browsing: false
    property bool browseHidden: false
    property var listing: null
    property string browseError: ""
    property int handledRequest: 0
    readonly property bool browseRunning: actionRunning && action.name === "browse"
    readonly property var entries: listing ? listing.entries : []
    readonly property var menuRequest: job.menuRequest || ({ id: "", serial: 0 })
    readonly property bool canBrowse: supported && hostField.text.trim() !== "" && userField.text.trim() !== ""

    readonly property string auth: authChoice.currentValue || "password"
    readonly property bool usesPassword: auth === "password" || auth === "interactive"
    readonly property string targetText: {
        const server = hostField.text.trim()
        const user = userField.text.trim()
        if (server === "" || user === "")
            return qsTr("Not set up yet")
        const port = portField.text.trim()
        return user + "@" + server + (port !== "" && port !== "22" ? ":" + port : "") + ":" + (folderField.text.trim() || "~")
    }

    SystemPalette { id: systemColors }

    function refreshSecrets() {
        passwordSaved = supported && host.hasSecret("password")
        passphraseSaved = supported && host.hasSecret("passphrase")
    }

    function form() {
        return {
            host: hostField.text.trim(),
            port: portField.text.trim() || "22",
            user: userField.text.trim(),
            auth: root.auth,
            keyFile: keyField.text.trim(),
            folder: folderField.text.trim(),
            overwrite: overwriteSwitch.checked,
            afterUpload: afterChoice.currentValue
        }
    }

    function loadForm() {
        hostField.text = saved.host || ""
        portField.text = saved.port ? String(saved.port) : "22"
        userField.text = saved.user || ""
        authChoice.currentIndex = Math.max(0, authChoice.indexOfValue(saved.auth || "password"))
        keyField.text = saved.keyFile || ""
        folderField.text = saved.folder || ""
        overwriteSwitch.checked = saved.overwrite === true
        afterChoice.currentIndex = Math.max(0, afterChoice.indexOfValue(saved.afterUpload || "keep"))
        dirty = false
    }

    function save() {
        if (!supported || !host.savePluginSettings(form()))
            return false
        if (passwordField.text !== "") {
            host.saveSecret("password", passwordField.text)
            passwordField.text = ""
        }
        if (passphraseField.text !== "") {
            host.saveSecret("passphrase", passphraseField.text)
            passphraseField.text = ""
        }
        refreshSecrets()
        dirty = false
        showAction = false
        notice = qsTr("Saved.")
        return true
    }

    function runAction(name, activity) {
        if (!save())
            return
        notice = ""
        showAction = true
        if (activity !== "" && typeof host.setActivity === "function")
            host.setActivity(activity)
        if (!host.runUploadAction(name, form()) && typeof host.setActivity === "function")
            host.setActivity("")
    }

    onActionRunningChanged: {
        if (!actionRunning && host && typeof host.setActivity === "function")
            host.setActivity("")
        if (!actionRunning && action.name === "browse")
            browsed()
    }

    function browseTo(path) {
        if (!canBrowse || actionRunning)
            return
        browsing = true
        browseError = ""
        const options = form()
        options.browsePath = path
        options.browseHidden = browseHidden
        host.runUploadAction("browse", options)
    }

    function browsed() {
        if (!action.ok) {
            browseError = action.text
            return
        }
        try {
            listing = JSON.parse(action.text)
        } catch (error) {
            browseError = qsTr("The server's answer could not be read.")
        }
    }

    function childPath(name) {
        return listing.path === "/" ? "/" + name : listing.path + "/" + name
    }

    function parentPath(path) {
        const cut = path.lastIndexOf("/")
        return cut <= 0 ? "/" : path.substring(0, cut)
    }

    function crumbs(path) {
        const parts = [{ name: "/", path: "/" }]
        let built = ""
        for (const part of path.split("/")) {
            if (part === "")
                continue
            built += "/" + part
            parts.push({ name: part, path: built })
        }
        return parts
    }

    function humanSize(bytes) {
        const units = ["B", "KB", "MB", "GB", "TB"]
        let value = bytes
        let unit = 0
        while (value >= 1024 && unit < units.length - 1) {
            value /= 1024
            unit++
        }
        return (unit === 0 ? value : value.toFixed(value < 10 ? 1 : 0)) + " " + units[unit]
    }

    function useFolder() {
        folderField.text = listing.path
        browsing = false
        if (save())
            notice = qsTr("Uploads now go to %1.").arg(listing.path)
    }

    function handleMenu() {
        if (menuRequest.serial <= handledRequest)
            return
        handledRequest = menuRequest.serial
        if (menuRequest.id === "browse")
            browseTo("")
    }

    onMenuRequestChanged: handleMenu()

    Component.onCompleted: {
        loadForm()
        refreshSecrets()
        handleMenu()
    }

    // MediaFlo's line icons, drawn in `ink`.
    component Glyph: Image {
        property string iconName: ""
        property color ink: root.textColor
        readonly property string drawing: root.hostIcons[iconName] || ""
        visible: drawing !== ""
        width: 16
        height: 16
        sourceSize: Qt.size(width, height)
        source: visible ? "data:image/svg+xml;utf8," + encodeURIComponent(drawing.replace("COLOR", String(ink))) : ""
    }

    component Hint: Text {
        Layout.fillWidth: true
        color: root.mutedColor
        font.pixelSize: 11
        wrapMode: Text.WordWrap
    }

    // A Settings card: panel, rounded, with a title and a short description.
    component Card: Rectangle {
        id: card
        property string title: ""
        property string description: ""
        default property alias content: body.data
        Layout.fillWidth: true
        implicitHeight: cardContent.implicitHeight + 30
        radius: 14 * root.cornerScale
        color: root.panelColor
        border.color: root.borderColor
        ColumnLayout {
            id: cardContent
            anchors { fill: parent; margins: 15 }
            spacing: 11
            Text {
                Layout.fillWidth: true
                text: card.title
                color: root.textColor
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }
            Text {
                Layout.fillWidth: true
                visible: card.description !== ""
                text: card.description
                color: root.mutedColor
                font.pixelSize: 12
                wrapMode: Text.WordWrap
            }
            ColumnLayout {
                id: body
                Layout.fillWidth: true
                spacing: 12
            }
        }
    }

    // A muted label over its control, as in Settings.
    component Labeled: ColumnLayout {
        property string label: ""
        Layout.fillWidth: true
        spacing: 5
        Text {
            text: parent.label
            color: root.mutedColor
            font.pixelSize: 12
        }
    }

    component FormTextField: TextField {
        id: field
        Layout.fillWidth: true
        implicitHeight: 36
        leftPadding: 10
        rightPadding: 10
        font.pixelSize: 13
        verticalAlignment: TextInput.AlignVCenter
        color: root.textColor
        placeholderTextColor: root.mutedColor
        selectionColor: root.accentColor
        selectedTextColor: root.accentTextColor
        opacity: enabled ? 1 : 0.48
        selectByMouse: true
        onTextEdited: root.dirty = true
        Accessible.role: Accessible.EditableText
        background: Rectangle {
            radius: 8 * root.cornerScale
            color: root.windowColor
            border.width: field.activeFocus ? 1 : 0
            border.color: root.accentColor
        }
    }

    component ActionButton: Button {
        id: button
        property bool primary: false
        property bool danger: false
        property string iconName: ""
        property string tip: ""
        readonly property color ink: primary ? root.accentTextColor : danger ? root.badColor : root.textColor
        padding: 8
        leftPadding: 14
        rightPadding: 14
        implicitHeight: 34
        opacity: enabled ? 1 : 0.48
        Accessible.name: text
        ToolTip.visible: hovered && tip !== ""
        ToolTip.text: tip
        ToolTip.delay: 500
        contentItem: Item {
            implicitWidth: caption.implicitWidth + (glyph.visible ? 22 : 0)
            implicitHeight: caption.implicitHeight
            Row {
                anchors.centerIn: parent
                spacing: 6
                Glyph {
                    id: glyph
                    anchors.verticalCenter: parent.verticalCenter
                    iconName: button.iconName
                    ink: button.ink
                }
                Text {
                    id: caption
                    anchors.verticalCenter: parent.verticalCenter
                    text: button.text
                    color: button.ink
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                }
            }
        }
        background: Rectangle {
            radius: 8 * root.cornerScale
            color: button.primary ? (button.down ? Qt.darker(root.accentColor, 1.15) : button.hovered ? Qt.lighter(root.accentColor, 1.1) : root.accentColor)
                   : button.down || button.hovered ? root.raisedColor : "transparent"
            border.width: button.primary && !button.activeFocus ? 0 : 1
            border.color: button.activeFocus ? (button.primary ? root.textColor : root.accentColor) : root.borderColor
        }
    }

    component FormSelect: ComboBox {
        id: select
        Layout.preferredWidth: 300
        Layout.maximumWidth: 360
        textRole: "text"
        valueRole: "value"
        font.pixelSize: 12
        implicitHeight: 36
        leftPadding: 10
        rightPadding: 28
        opacity: enabled ? 1 : 0.48
        onActivated: root.dirty = true
        contentItem: Text {
            text: select.displayText
            color: root.textColor
            font.pixelSize: select.font.pixelSize
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        indicator: Text {
            x: select.width - width - 10
            y: (select.height - height) / 2
            text: select.popup.visible ? "\u2303" : "\u2304"
            color: root.mutedColor
            font.pixelSize: 12
        }
        background: Rectangle {
            color: root.windowColor
            radius: 8 * root.cornerScale
            border.width: select.visualFocus || select.popup.visible ? 1 : 0
            border.color: root.accentColor
        }
        delegate: ItemDelegate {
            id: option
            required property int index
            required property var modelData
            width: ListView.view ? ListView.view.width : select.width
            height: 32
            leftPadding: 8
            rightPadding: 8
            highlighted: select.highlightedIndex === index
            contentItem: Text {
                text: option.modelData.text
                color: root.textColor
                font.pixelSize: select.font.pixelSize
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
            background: Rectangle {
                radius: 6 * root.cornerScale
                color: select.currentIndex === option.index || option.highlighted ? root.selectedColor
                       : option.hovered ? root.panelColor : "transparent"
            }
        }
        popup: Popup {
            y: select.height + 2
            width: select.width
            implicitHeight: select.count * 32 + 8
            padding: 4
            background: Rectangle {
                radius: 8 * root.cornerScale
                color: root.raisedColor
                border.color: root.borderColor
            }
            contentItem: ListView {
                clip: true
                interactive: false
                model: select.popup.visible ? select.delegateModel : null
                currentIndex: select.highlightedIndex
            }
        }
    }

    component FormSwitch: Switch {
        id: toggle
        implicitHeight: 26
        padding: 0
        spacing: 9
        opacity: enabled ? 1 : 0.48
        // Off for switches that change the view rather than a setting.
        property bool setting: true
        onToggled: if (setting) root.dirty = true
        indicator: Rectangle {
            width: 38
            height: 22
            y: (toggle.height - height) / 2
            radius: root.cornerScale > 0 ? 11 : 2
            color: toggle.checked ? root.accentColor : root.borderColor
            border.width: toggle.visualFocus ? 1 : 0
            border.color: root.textColor
            Behavior on color { ColorAnimation { duration: 140 } }
            Rectangle {
                width: 18
                height: 18
                x: toggle.checked ? parent.width - width - 2 : 2
                y: 2
                radius: root.cornerScale > 0 ? 9 : 2
                color: "white"
                Behavior on x { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
            }
        }
        contentItem: Text {
            leftPadding: toggle.indicator.width + toggle.spacing
            text: toggle.text
            color: root.textColor
            font.pixelSize: 12
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.WordWrap
        }
    }

    // "Saved in the system keyring" beside a secret's label, with a way to forget it.
    component SavedSecret: RowLayout {
        id: secret
        property bool shown: false
        signal forget()
        visible: shown
        spacing: 6
        Glyph { iconName: "check"; ink: root.goodColor; width: 12; height: 12 }
        Text {
            text: qsTr("Saved in the system keyring")
            color: root.mutedColor
            font.pixelSize: 11
        }
        Text {
            text: qsTr("Forget")
            color: root.accentColor
            font.pixelSize: 11
            font.underline: forgetMouse.containsMouse
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Forget the saved secret")
            MouseArea {
                id: forgetMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: secret.forget()
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Header: Courier's logo and the server files go to, marked as remote like MediaFlo's footer target.
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 22
            Layout.rightMargin: 22
            Layout.topMargin: 18
            Layout.bottomMargin: 14
            spacing: 12
            Image {
                objectName: "courierLogo"
                Layout.preferredWidth: 40
                Layout.preferredHeight: 40
                source: Qt.resolvedUrl("logo.svg")
                sourceSize: Qt.size(80, 80)
                smooth: true
                Accessible.name: qsTr("Courier logo")
            }
            ColumnLayout {
                spacing: 1
                Text {
                    text: qsTr("Courier")
                    color: root.textColor
                    font.pixelSize: 21
                    font.weight: Font.Bold
                }
                Text {
                    objectName: "courierTagline"
                    text: qsTr("Sorted here. Delivered there.")
                    color: root.mutedColor
                    font.pixelSize: 12
                }
            }
            Item { Layout.fillWidth: true }
            Rectangle {
                objectName: "courierTarget"
                visible: root.wide
                Layout.maximumWidth: 330
                implicitWidth: targetRow.implicitWidth + 26
                implicitHeight: 30
                radius: 8 * root.cornerScale
                color: "transparent"
                border.width: 1
                border.color: root.borderColor
                RowLayout {
                    id: targetRow
                    anchors.fill: parent
                    anchors.leftMargin: 13
                    anchors.rightMargin: 13
                    spacing: 6
                    Rectangle {
                        implicitWidth: badge.implicitWidth + 12
                        implicitHeight: 16
                        radius: 4 * root.cornerScale
                        color: Qt.rgba(root.remoteColor.r, root.remoteColor.g, root.remoteColor.b, 0.16)
                        Text {
                            id: badge
                            anchors.centerIn: parent
                            text: "SFTP"
                            color: root.remoteColor
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            font.letterSpacing: 0.6
                        }
                    }
                    Text {
                        Layout.fillWidth: true
                        text: root.targetText
                        color: root.textColor
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        elide: Text.ElideMiddle
                    }
                }
            }
        }

        Flickable {
            id: view
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: cards.implicitHeight + 18
            visible: !root.browsing
            enabled: root.supported
            ScrollBar.vertical: MediaScrollBar {}
            FastWheel { flickable: view }

            ColumnLayout {
                id: cards
                x: 18
                width: view.width - 36
                spacing: 14

                // The same banner MediaFlo's inspector uses: a tinted strip with a colored edge.
                Rectangle {
                    id: banner
                    objectName: "courierBanner"
                    Layout.fillWidth: true
                    readonly property color tint: !root.supported ? root.badColor : job.uploadSelected ? root.remoteColor : root.mutedColor
                    implicitHeight: bannerBody.implicitHeight + 18
                    radius: 9 * root.cornerScale
                    color: Qt.rgba(tint.r, tint.g, tint.b, 0.14)
                    border.color: Qt.rgba(tint.r, tint.g, tint.b, 0.34)
                    Rectangle { width: 4; height: parent.height; radius: 2; color: banner.tint }
                    ColumnLayout {
                        id: bannerBody
                        x: 16
                        width: parent.width - 26
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 3
                        Text {
                            Layout.fillWidth: true
                            text: !root.supported ? qsTr("Courier needs MediaFlo 1.13.4 or later")
                                  : job.uploadSelected ? qsTr("Applied files upload to this server")
                                  : qsTr("Not in use yet")
                            color: root.textColor
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            Layout.fillWidth: true
                            text: !root.supported ? qsTr("Update MediaFlo to upload files with Courier.")
                                  : job.uploadSelected ? qsTr("To keep files on this computer instead, click the SFTP target beside Upload to in MediaFlo's main window and pick This computer.")
                                  : qsTr("Click the target beside Move to in MediaFlo's main window and pick the SFTP server.")
                            color: root.mutedColor
                            font.pixelSize: 12
                            wrapMode: Text.WordWrap
                        }
                    }
                }

                Card {
                    title: qsTr("Server")
                    description: qsTr("Files keep the folders MediaFlo gives them, such as Movies/Film (2020)/, under the folder here. Missing folders are created.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: root.wide ? 2 : 1
                        columnSpacing: 12
                        rowSpacing: 12
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8
                            Labeled {
                                label: qsTr("Address")
                                FormTextField {
                                    id: hostField
                                    objectName: "hostField"
                                    placeholderText: qsTr("nas.local or 192.168.1.20")
                                    Accessible.name: qsTr("Server address")
                                }
                            }
                            Labeled {
                                label: qsTr("Port")
                                Layout.fillWidth: false
                                Layout.preferredWidth: 76
                                FormTextField {
                                    id: portField
                                    validator: IntValidator { bottom: 1; top: 65535 }
                                    Accessible.name: qsTr("Port")
                                }
                            }
                        }
                        Labeled {
                            label: qsTr("Folder on the server")
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                FormTextField {
                                    id: folderField
                                    placeholderText: qsTr("/srv/media — leave empty for the home folder")
                                    Accessible.name: qsTr("Folder on the server")
                                }
                                ActionButton {
                                    objectName: "browseButton"
                                    text: qsTr("Browse")
                                    iconName: "folder"
                                    implicitHeight: 36
                                    enabled: root.canBrowse && !root.actionRunning
                                    tip: qsTr("Sign in and look through the folders on the server")
                                    onClicked: root.browseTo("")
                                }
                            }
                        }
                    }
                }

                Card {
                    title: qsTr("Sign in")
                    description: qsTr("Passwords and passphrases stay in the system keyring, never in MediaFlo's settings.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: root.wide ? 2 : 1
                        columnSpacing: 12
                        rowSpacing: 12
                        Labeled {
                            label: qsTr("User name")
                            FormTextField {
                                id: userField
                                Accessible.name: qsTr("User name")
                            }
                        }
                        Labeled {
                            label: qsTr("Sign in with")
                            FormSelect {
                                id: authChoice
                                Accessible.name: qsTr("Sign in with")
                                model: [
                                    { text: qsTr("Password"), value: "password" },
                                    { text: qsTr("SSH key file"), value: "key" },
                                    { text: qsTr("Keys in ssh-agent"), value: "agent" },
                                    { text: qsTr("Password and one-time code"), value: "interactive" }
                                ]
                            }
                        }
                    }
                    Labeled {
                        visible: root.usesPassword
                        label: qsTr("Password")
                        FormTextField {
                            id: passwordField
                            Layout.maximumWidth: root.wide ? userField.width : -1
                            echoMode: TextInput.Password
                            placeholderText: root.passwordSaved ? qsTr("Type to replace the saved password") : ""
                            Accessible.name: qsTr("Password")
                        }
                        SavedSecret {
                            shown: root.passwordSaved
                            onForget: {
                                root.host.saveSecret("password", "")
                                root.refreshSecrets()
                            }
                        }
                    }
                    GridLayout {
                        visible: root.auth === "key"
                        Layout.fillWidth: true
                        columns: root.wide ? 2 : 1
                        columnSpacing: 12
                        rowSpacing: 12
                        Labeled {
                            label: qsTr("Key file")
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                FormTextField {
                                    id: keyField
                                    placeholderText: "~/.ssh/id_ed25519"
                                    Accessible.name: qsTr("Key file")
                                }
                                ActionButton {
                                    text: qsTr("Browse")
                                    iconName: "folder"
                                    onClicked: {
                                        const chosen = root.host.chooseFile(qsTr("Choose an SSH key"), keyField.text || "~/.ssh")
                                        if (chosen !== "") {
                                            keyField.text = chosen
                                            root.dirty = true
                                        }
                                    }
                                }
                            }
                        }
                        Labeled {
                            label: qsTr("Passphrase")
                            FormTextField {
                                id: passphraseField
                                echoMode: TextInput.Password
                                placeholderText: root.passphraseSaved ? qsTr("Type to replace the saved passphrase") : qsTr("None, or ask each time")
                                Accessible.name: qsTr("Key passphrase")
                            }
                            SavedSecret {
                                shown: root.passphraseSaved
                                onForget: {
                                    root.host.saveSecret("passphrase", "")
                                    root.refreshSecrets()
                                }
                            }
                        }
                    }
                    Hint {
                        visible: root.auth === "interactive"
                        text: qsTr("Courier asks for the code at each upload. Automation can't type codes, so it can't upload to this server.")
                    }
                    Hint {
                        visible: root.supported && job.secretsAvailable === false
                        color: root.warnColor
                        text: qsTr("No system keyring is available, so passwords can't be saved. Courier asks for them at each upload, and Automation can't upload.")
                    }
                }

                Card {
                    title: qsTr("Uploads")
                    description: qsTr("Each file is sent as name.part and renamed once complete, so the server never shows half a file.")
                    FormSwitch {
                        id: overwriteSwitch
                        Layout.fillWidth: true
                        text: qsTr("Replace files already on the server")
                    }
                    Labeled {
                        label: qsTr("After uploading")
                        FormSelect {
                            id: afterChoice
                            Accessible.name: qsTr("After uploading")
                            model: [
                                { text: qsTr("Keep the files on this computer"), value: "keep" },
                                { text: qsTr("Delete them from this computer"), value: "delete" }
                            ]
                        }
                    }
                    Hint {
                        text: qsTr("Undo in MediaFlo changes only files on this computer; uploaded copies stay on the server.")
                    }
                }
            }
        }

        // The server browser, in place of the settings while open.
        ColumnLayout {
            objectName: "courierBrowser"
            visible: root.browsing
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: 18
            Layout.rightMargin: 18
            Layout.bottomMargin: 14
            spacing: 10
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                ActionButton {
                    text: qsTr("Up")
                    iconName: "up"
                    enabled: !!root.listing && root.listing.path !== "/" && !root.actionRunning
                    onClicked: root.browseTo(root.parentPath(root.listing.path))
                }
                Flickable {
                    id: crumbView
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    contentWidth: crumbRow.implicitWidth
                    contentX: Math.max(0, contentWidth - width)
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    Row {
                        id: crumbRow
                        height: parent.height
                        spacing: 2
                        Repeater {
                            model: root.listing ? root.crumbs(root.listing.path) : []
                            Row {
                                id: crumb
                                required property var modelData
                                required property int index
                                readonly property bool last: index === (root.listing ? root.crumbs(root.listing.path).length - 1 : 0)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2
                                Text {
                                    visible: crumb.index > 1
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "›"
                                    color: root.mutedColor
                                    font.pixelSize: 13
                                }
                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: crumbText.implicitWidth + 12
                                    height: 26
                                    radius: 6 * root.cornerScale
                                    color: crumbMouse.containsMouse && !crumb.last ? root.raisedColor : "transparent"
                                    Text {
                                        id: crumbText
                                        anchors.centerIn: parent
                                        text: crumb.modelData.name
                                        color: crumb.last ? root.textColor : root.mutedColor
                                        font.pixelSize: 13
                                        font.weight: crumb.last ? Font.DemiBold : Font.Normal
                                    }
                                    MouseArea {
                                        id: crumbMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        enabled: !crumb.last && !root.actionRunning
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.browseTo(crumb.modelData.path)
                                    }
                                }
                            }
                        }
                    }
                }
                FormSwitch {
                    setting: false
                    text: qsTr("Hidden items")
                    checked: root.browseHidden
                    enabled: !root.actionRunning
                    onToggled: {
                        root.browseHidden = checked
                        if (root.listing)
                            root.browseTo(root.listing.path)
                    }
                }
                ActionButton {
                    text: qsTr("Refresh")
                    enabled: !root.actionRunning
                    onClicked: root.browseTo(root.listing ? root.listing.path : "")
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 12 * root.cornerScale
                color: root.panelColor
                border.color: root.borderColor
                clip: true
                ListView {
                    id: files
                    objectName: "courierFiles"
                    anchors.fill: parent
                    anchors.margins: 6
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.entries
                    ScrollBar.vertical: MediaScrollBar {}
                    opacity: root.browseRunning ? 0.5 : 1
                    delegate: Rectangle {
                        id: row
                        required property var modelData
                        width: ListView.view.width
                        height: 34
                        radius: 7 * root.cornerScale
                        color: rowMouse.containsMouse && modelData.folder ? root.raisedColor : "transparent"
                        Accessible.role: Accessible.ListItem
                        Accessible.name: modelData.name
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 12
                            spacing: 10
                            Glyph {
                                iconName: row.modelData.folder ? "folder" : "file"
                                ink: row.modelData.folder ? root.remoteColor : root.mutedColor
                            }
                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.name
                                color: root.textColor
                                font.pixelSize: 13
                                elide: Text.ElideMiddle
                            }
                            Text {
                                visible: !row.modelData.folder
                                text: root.humanSize(row.modelData.size)
                                color: root.mutedColor
                                font.pixelSize: 12
                            }
                            Text {
                                visible: root.wide && row.modelData.modified > 0
                                Layout.preferredWidth: 130
                                horizontalAlignment: Text.AlignRight
                                text: new Date(row.modelData.modified * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat)
                                color: root.mutedColor
                                font.pixelSize: 12
                            }
                        }
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: row.modelData.folder && !root.actionRunning
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.browseTo(root.childPath(row.modelData.name))
                        }
                    }
                }
                Text {
                    anchors.centerIn: parent
                    width: parent.width - 60
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    visible: !root.browseRunning && (root.browseError !== "" || (!!root.listing && root.entries.length === 0))
                    text: root.browseError !== "" ? root.browseError : qsTr("This folder is empty.")
                    color: root.browseError !== "" ? root.badColor : root.mutedColor
                    font.pixelSize: 13
                }
            }
            Hint {
                visible: !!root.listing && root.listing.more > 0
                text: qsTr("Showing the first %1 items; %2 more are not listed.").arg(root.entries.length).arg(root.listing ? root.listing.more : 0)
            }
        }

        // The footer bar of MediaFlo's Settings: status on the left, actions on the right.
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 58
            color: root.windowColor
            Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: root.borderColor }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 22
                anchors.rightMargin: 22
                spacing: 8
                Rectangle {
                    visible: status.result || root.actionRunning
                    Layout.preferredWidth: 8
                    Layout.preferredHeight: 8
                    radius: 4
                    color: root.actionRunning ? root.accentColor : root.action.ok ? root.goodColor : root.badColor
                }
                Text {
                    id: status
                    objectName: "courierStatus"
                    readonly property bool result: !root.actionRunning && !root.dirty && root.showAction && root.action.text !== ""
                                                   && root.action.name !== "browse"
                    readonly property string place: root.browsing && root.listing
                        ? (root.listing.path === root.listing.root ? qsTr("%1 · the upload folder").arg(root.listing.path) : root.listing.path)
                        : ""
                    Layout.fillWidth: true
                    text: root.actionRunning ? (root.action.text || qsTr("Working…"))
                          : root.browsing ? place
                          : root.dirty ? qsTr("Save to keep your changes.")
                          : result ? root.action.text : root.notice
                    color: result ? (root.action.ok ? root.goodColor : root.badColor) : root.actionRunning ? root.textColor : root.mutedColor
                    font.pixelSize: result || root.actionRunning ? 12 : 11
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                MediaProgressBar {
                    visible: root.actionRunning
                    indeterminate: true
                    Layout.preferredWidth: 70
                    Accessible.name: qsTr("Working")
                }
                ActionButton {
                    visible: root.browsing && root.browseRunning
                    text: qsTr("Cancel")
                    iconName: "stop"
                    onClicked: root.host.cancelUploadAction()
                }
                ActionButton {
                    visible: root.browsing
                    text: qsTr("Back to settings")
                    onClicked: root.browsing = false
                }
                ActionButton {
                    objectName: "useFolderButton"
                    visible: root.browsing
                    text: qsTr("Upload here")
                    iconName: "check"
                    primary: true
                    tip: root.listing ? qsTr("Send uploads to %1").arg(root.listing.path) : ""
                    enabled: !!root.listing && !root.actionRunning && root.listing.path !== root.listing.root
                    onClicked: root.useFolder()
                }
                ActionButton {
                    visible: !root.browsing
                    text: root.actionRunning ? qsTr("Cancel") : qsTr("Forget server key")
                    danger: !root.actionRunning
                    iconName: root.actionRunning ? "stop" : "trash"
                    tip: root.actionRunning ? "" : qsTr("Use this only when you know the server's key changed, such as after reinstalling it.")
                    enabled: root.supported
                    onClicked: root.actionRunning ? root.host.cancelUploadAction() : root.runAction("forget", "")
                }
                ActionButton {
                    visible: !root.browsing
                    text: qsTr("Test connection")
                    iconName: "bolt"
                    enabled: root.supported && !root.actionRunning
                    onClicked: root.runAction("test", qsTr("Testing the connection to %1").arg(hostField.text.trim()))
                }
                ActionButton {
                    visible: !root.browsing
                    text: qsTr("Save")
                    primary: true
                    enabled: root.supported && !root.actionRunning
                    onClicked: root.save()
                }
            }
        }
    }
}
