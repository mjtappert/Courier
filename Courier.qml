import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import MediaFlo.PluginControls 1.0

// Courier's window: where applied files are uploaded, how to sign in, and what happens after an upload. The upload
// itself runs in courier.py when MediaFlo applies files with Courier chosen beside "Move to" in the main window.
Item {
    id: root
    implicitWidth: 720
    implicitHeight: 640

    readonly property var host: typeof transcoder === "undefined" ? null : transcoder // qmllint disable unqualified
    readonly property var hostTheme: typeof theme === "undefined" ? null : theme // qmllint disable unqualified
    readonly property var hostIcons: typeof icons === "undefined" ? ({}) : icons // qmllint disable unqualified
    readonly property var job: host ? host.state : ({})
    readonly property bool supported: job.canUpload === true
    readonly property var saved: job.pluginSettings || ({})
    readonly property var action: job.uploadAction || ({ name: "", running: false, ok: true, text: "" })
    readonly property bool actionRunning: action.running === true

    readonly property color textColor: hostTheme ? hostTheme.text : systemColors.windowText
    readonly property color mutedColor: hostTheme ? hostTheme.muted : systemColors.placeholderText
    readonly property color panelColor: hostTheme ? hostTheme.panel : systemColors.window
    readonly property color borderColor: hostTheme ? hostTheme.border : systemColors.mid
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
            auth: authChoice.currentValue,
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
        if (!supported)
            return false
        if (!host.savePluginSettings(form()))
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
        if (typeof host.setActivity === "function")
            host.setActivity(activity)
        if (!host.runUploadAction(name, form()) && typeof host.setActivity === "function")
            host.setActivity("")
    }

    onActionRunningChanged: {
        if (!actionRunning && host && typeof host.setActivity === "function")
            host.setActivity("")
    }

    Component.onCompleted: {
        loadForm()
        refreshSecrets()
    }

    component Glyph: Image {
        property string iconName: ""
        property color ink: root.textColor
        readonly property string drawing: root.hostIcons[iconName] || root.hostIcons["export"] || ""
        visible: drawing !== ""
        sourceSize: Qt.size(width, height)
        source: visible ? "data:image/svg+xml;utf8," + encodeURIComponent(drawing.replace("COLOR", String(ink))) : ""
    }

    component Hint: Label {
        color: root.mutedColor
        font.pixelSize: 12
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }

    component FieldLabel: Label {
        color: root.textColor
        font.pixelSize: 13
        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
    }

    component Field: TextField {
        Layout.fillWidth: true
        Layout.maximumWidth: 420
        font.pixelSize: 14
        selectByMouse: true
        onTextEdited: root.dirty = true
    }

    component Card: Frame {
        property alias title: heading.text
        default property alias content: body.data
        Layout.fillWidth: true
        padding: 14
        background: Rectangle {
            color: root.panelColor
            border.color: root.borderColor
            radius: 12 * root.cornerScale
        }
        contentItem: ColumnLayout {
            spacing: 10
            Label {
                id: heading
                color: root.textColor
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }
            ColumnLayout {
                id: body
                Layout.fillWidth: true
                spacing: 8
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 16
        spacing: 10

        RowLayout {
            spacing: 10
            Glyph {
                iconName: "server"
                ink: root.remoteColor
                Layout.preferredWidth: 26
                Layout.preferredHeight: 26
            }
            ColumnLayout {
                spacing: 0
                Label {
                    text: qsTr("Courier")
                    color: root.textColor
                    font.pixelSize: 22
                    font.bold: true
                }
                Label {
                    text: qsTr("Upload the files MediaFlo applies to a server over SFTP")
                    color: root.mutedColor
                    font.pixelSize: 12
                }
            }
        }

        Rectangle {
            objectName: "courierBanner"
            Layout.fillWidth: true
            implicitHeight: bannerText.implicitHeight + 16
            radius: 8 * root.cornerScale
            readonly property color tone: !root.supported ? root.badColor : job.uploadSelected ? root.remoteColor : root.mutedColor
            color: Qt.rgba(tone.r, tone.g, tone.b, 0.14)
            border.color: tone
            Label {
                id: bannerText
                anchors.fill: parent
                anchors.margins: 8
                wrapMode: Text.Wrap
                color: root.textColor
                font.pixelSize: 13
                text: !root.supported
                      ? qsTr("Courier needs MediaFlo 1.13.4 or later. Update MediaFlo to upload files with it.")
                      : job.uploadSelected
                        ? qsTr("Applied files are uploaded to this server. Pick “This computer” beside Move to in MediaFlo's main window to stop.")
                        : qsTr("Courier is set up but not in use. To upload applied files here, click the target beside Move to in MediaFlo's main window and pick the SFTP server.")
            }
        }

        Flickable {
            id: view
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: cards.implicitHeight
            enabled: root.supported
            ScrollBar.vertical: MediaScrollBar {}
            FastWheel { flickable: view }

            ColumnLayout {
                id: cards
                width: view.width - 16
                spacing: 12

                Card {
                    title: qsTr("Server")
                    GridLayout {
                        columns: 2
                        columnSpacing: 10
                        rowSpacing: 8
                        Layout.fillWidth: true
                        FieldLabel { text: qsTr("Address") }
                        Field {
                            id: hostField
                            objectName: "hostField"
                            placeholderText: qsTr("nas.local or 192.168.1.20")
                            Accessible.name: qsTr("Server address")
                        }
                        FieldLabel { text: qsTr("Port") }
                        Field {
                            id: portField
                            Layout.maximumWidth: 100
                            validator: IntValidator { bottom: 1; top: 65535 }
                            Accessible.name: qsTr("Port")
                        }
                        FieldLabel { text: qsTr("User name") }
                        Field {
                            id: userField
                            Accessible.name: qsTr("User name")
                        }
                        FieldLabel { text: qsTr("Folder") }
                        Field {
                            id: folderField
                            placeholderText: qsTr("/media/library (empty: the home folder)")
                            Accessible.name: qsTr("Folder on the server")
                        }
                    }
                    Hint {
                        text: qsTr("Files keep the folders MediaFlo gives them, such as Movies/Film (2020)/, under this folder. Missing folders are created.")
                    }
                }

                Card {
                    title: qsTr("Sign in")
                    GridLayout {
                        columns: 2
                        columnSpacing: 10
                        rowSpacing: 8
                        Layout.fillWidth: true
                        FieldLabel { text: qsTr("Sign in with") }
                        ComboBox {
                            id: authChoice
                            Layout.preferredWidth: 300
                            textRole: "text"
                            valueRole: "value"
                            model: [
                                { text: qsTr("Password"), value: "password" },
                                { text: qsTr("SSH key file"), value: "key" },
                                { text: qsTr("Keys in ssh-agent"), value: "agent" },
                                { text: qsTr("Password and one-time code"), value: "interactive" }
                            ]
                            onActivated: root.dirty = true
                            Accessible.name: qsTr("Sign in with")
                        }
                        FieldLabel {
                            text: qsTr("Password")
                            visible: authChoice.currentValue === "password" || authChoice.currentValue === "interactive"
                        }
                        Field {
                            id: passwordField
                            visible: authChoice.currentValue === "password" || authChoice.currentValue === "interactive"
                            echoMode: TextInput.Password
                            placeholderText: root.passwordSaved ? qsTr("Saved in the system keyring") : qsTr("Not saved")
                            Accessible.name: qsTr("Password")
                        }
                        FieldLabel {
                            text: qsTr("Key file")
                            visible: authChoice.currentValue === "key"
                        }
                        RowLayout {
                            visible: authChoice.currentValue === "key"
                            Layout.fillWidth: true
                            Field {
                                id: keyField
                                placeholderText: "~/.ssh/id_ed25519"
                                Accessible.name: qsTr("Key file")
                            }
                            Button {
                                text: qsTr("Browse…")
                                onClicked: {
                                    const chosen = root.host.chooseFile(qsTr("Choose an SSH key"), keyField.text || "~/.ssh")
                                    if (chosen !== "") {
                                        keyField.text = chosen
                                        root.dirty = true
                                    }
                                }
                            }
                        }
                        FieldLabel {
                            text: qsTr("Passphrase")
                            visible: authChoice.currentValue === "key"
                        }
                        Field {
                            id: passphraseField
                            visible: authChoice.currentValue === "key"
                            echoMode: TextInput.Password
                            placeholderText: root.passphraseSaved ? qsTr("Saved in the system keyring") : qsTr("None, or ask each time")
                            Accessible.name: qsTr("Key passphrase")
                        }
                    }
                    Hint {
                        visible: authChoice.currentValue === "interactive"
                        text: qsTr("Courier asks for the code each time. Automation cannot type codes, so it cannot upload to a server that needs one.")
                    }
                    Hint {
                        visible: root.supported && job.secretsAvailable === false
                        color: root.warnColor
                        text: qsTr("No system keyring is available, so passwords cannot be saved. Courier asks for them when it uploads, and Automation cannot upload.")
                    }
                    RowLayout {
                        visible: root.passwordSaved || root.passphraseSaved
                        Hint { text: qsTr("Passwords are kept in the system keyring, never in MediaFlo's settings.") }
                        Button {
                            text: qsTr("Forget saved passwords")
                            onClicked: {
                                root.host.saveSecret("password", "")
                                root.host.saveSecret("passphrase", "")
                                root.refreshSecrets()
                                root.notice = qsTr("Saved passwords forgotten.")
                            }
                        }
                    }
                }

                Card {
                    title: qsTr("Uploads")
                    Switch {
                        id: overwriteSwitch
                        text: qsTr("Replace files already on the server")
                        onToggled: root.dirty = true
                    }
                    RowLayout {
                        spacing: 10
                        Label {
                            text: qsTr("After uploading")
                            color: root.textColor
                            font.pixelSize: 13
                        }
                        ComboBox {
                            id: afterChoice
                            Layout.preferredWidth: 300
                            textRole: "text"
                            valueRole: "value"
                            model: [
                                { text: qsTr("Keep the files on this computer"), value: "keep" },
                                { text: qsTr("Delete them from this computer"), value: "delete" }
                            ]
                            onActivated: root.dirty = true
                            Accessible.name: qsTr("After uploading")
                        }
                    }
                    Hint {
                        text: qsTr("Files are sent as name.part and renamed once complete, so the server never shows half a file. Undo in MediaFlo changes only files on this computer; uploaded copies stay on the server.")
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: root.borderColor
        }

        RowLayout {
            spacing: 8
            Label {
                id: statusLabel
                objectName: "courierStatus"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                font.pixelSize: 13
                readonly property bool result: !root.actionRunning && !root.dirty && root.showAction && root.action.text !== ""
                text: root.actionRunning ? (root.action.text || qsTr("Working…"))
                      : root.dirty ? qsTr("Unsaved changes")
                      : result ? root.action.text : root.notice
                color: result ? (root.action.ok ? root.goodColor : root.badColor) : root.actionRunning ? root.textColor : root.mutedColor
            }
            MediaProgressBar {
                visible: root.actionRunning
                indeterminate: true
                Layout.preferredWidth: 80
                Accessible.name: qsTr("Working")
            }
            Button {
                text: root.actionRunning ? qsTr("Cancel") : qsTr("Forget server key")
                enabled: root.supported
                onClicked: root.actionRunning ? root.host.cancelUploadAction()
                                              : root.runAction("forget", "")
            }
            Button {
                text: qsTr("Test connection")
                enabled: root.supported && !root.actionRunning
                onClicked: root.runAction("test", qsTr("Testing the connection to %1").arg(hostField.text.trim()))
            }
            Button {
                text: qsTr("Save")
                highlighted: true
                enabled: root.supported && !root.actionRunning
                onClicked: root.save()
            }
        }
    }
}
