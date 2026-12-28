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
    implicitWidth: 1040
    implicitHeight: 720
    color: theme.window
    // MediaFlo's messages float above the footer bar.
    property int messageInset: footerBar.visible ? footerBar.height : 0

    readonly property var host: typeof transcoder === "undefined" ? null : transcoder // qmllint disable unqualified
    readonly property var job: host ? host.state : ({})
    readonly property var saved: job.pluginSettings || ({})
    readonly property bool multipleConnections: job.uploadTargets === true
    readonly property bool supported: job.canUpload === true && (multipleConnections || saved.profiles === undefined)
    readonly property var connections: saved.profiles ?? (saved.host || saved.user
        ? [Object.assign({ profileId: "", profileName: qsTr("Existing connection"), showInMoveTo: true }, saved)] : [])
    property string connectionId: ""
    readonly property string browseServerName: {
        const entry = connections.find(item => item.profileId === connectionId)
        return entry && entry.profileName ? entry.profileName : entry && entry.host ? entry.host : qsTr("Server")
    }
    readonly property bool selectedForUpload: job.uploadSelected && (!multipleConnections
        || ((job.uploadTarget ?? "") === connectionId && connections.some(entry => entry.profileId === connectionId && entry.showInMoveTo)))
    readonly property var action: job.uploadAction || ({ name: "", running: false, ok: true, text: "" })
    readonly property bool actionRunning: action.running === true
    // How far along the running action says it is, from 0 to 1, or -1 when it can't say.
    readonly property real actionProgress: action.progress ?? -1
    // The actions that show the progress strip under the header.
    readonly property bool stripped: actionRunning && ["browse", "test", "signin", "forget", "measure"].includes(action.name)
    readonly property bool wide: width >= 620

    readonly property color dropRowColor: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.22)

    // The same window sizes as TME's size button; MediaFlo before setWindowSize only maximizes or goes full screen.
    readonly property bool canSizeWindow: typeof host?.setWindowSize === "function"
    readonly property string windowSize: job.windowSize ?? (job.fullScreen ? "fullScreen" : "standard")
    readonly property var windowSizes: (canSizeWindow ? [
        { label: qsTr("Small"), value: "small" },
        { label: qsTr("Standard"), value: "standard" },
        { label: qsTr("Large"), value: "large" }
    ] : [{ label: qsTr("Standard"), value: "standard" }]).concat([
        { label: qsTr("Maximize"), value: "maximized" },
        { label: qsTr("Full screen"), value: "fullScreen", shortcut: "F11" }
    ])

    function setWindowSize(name) {
        if (canSizeWindow)
            host.setWindowSize(name)
        else if (name === "fullScreen")
            host.showFullScreen()
        else if (name === "maximized")
            host.showMaximized()
        else
            host.showNormal()
    }

    property bool passwordSaved: false
    property bool passphraseSaved: false
    property bool dirty: false
    property bool showAction: false
    property string notice: ""

    // Courier opens on the server browser, or on the transfers when they were showing last; the settings open from
    // the gear, in place of either, and first while there is no server to browse.
    property bool showSettings: false
    // The transfers rather than the browser, while the settings are closed.
    property bool transfersPage: false
    // The server browser: what the last "browse" action listed.
    readonly property bool browsing: !showSettings && !transfersPage
    property bool browseHidden: false
    property var listing: null
    // "This computer" beside the server while browsing, as in a two-pane file manager; open or not is remembered,
    // with the folder shown and where the divider is, in the plugin settings' "view".
    readonly property var layoutView: saved.view || ({})
    readonly property bool canSplit: canQueue
    readonly property bool splitLocal: canSplit && layoutView.split === true
    property var localListing: null
    property var localPicked: ({})
    readonly property var localEntries: localListing ? localListing.entries : []
    readonly property int localPickedCount: Object.keys(localPicked).length
    // The window's width before showing "This computer" made it wider, and the width it was given, to undo it.
    property int grownFrom: 0
    property int grownTo: 0
    property real seenBrowseHistory: -1
    property bool serverStale: false
    property real serverRefreshed: 0
    // The connection browsed last, which "Browse servers" reopens when Move to isn't one of Courier's.
    property string lastBrowsedId: ""
    property string browseError: ""
    // Browsing the server from another computer (MediaFlo 1.17.5 and later), for the upload folder: its own listing,
    // so the window here keeps showing what it showed.
    property bool remoteBrowsing: false
    property bool remoteBrowsePending: false
    property var remoteListing: null
    property string remoteBrowseError: ""
    property int handledRequest: 0
    readonly property bool browseRunning: actionRunning && action.name === "browse"
    // What the picked files and folders add up to, shown for confirmation before they are queued; null otherwise.
    property var downloadSummary: null
    // A folder chosen with "Download to…", in place of MediaFlo's, for the files picked now.
    property string downloadTarget: ""
    onPickedChanged: {
        downloadSummary = null
        downloadTarget = ""
    }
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

    function secretName(name) {
        return connectionId === "" ? name : name + "-" + connectionId
    }

    function refreshSecrets() {
        passwordSaved = supported && host.hasSecret(secretName("password"))
        passphraseSaved = supported && host.hasSecret(secretName("passphrase"))
    }

    function forgetSecret(name) {
        if (!host.saveSecret(secretName(name), "")) {
            notice = qsTr("Could not remove the secret from the system keyring.")
            return false
        }
        refreshSecrets()
        return true
    }

    function form() {
        const values = {
            host: hostField.text.trim(),
            port: portField.text.trim() || "22",
            user: userField.text.trim(),
            auth: root.auth,
            keyFile: keyField.text.trim(),
            folder: folderField.text.trim(),
            overwrite: overwriteSwitch.checked,
            overwriteDownloads: overwriteDownloadsSwitch.checked,
            afterUpload: afterChoice.currentValue,
            simultaneous: simultaneousChoice.currentValue || 1,
            replaceDownloaded: replaceSwitch.checked,
            removeDownloaded: removeDownloadedSwitch.checked
        }
        return multipleConnections ? Object.assign(values, { profileId: connectionId,
            profileName: connectionName.text.trim(), showInMoveTo: showInMoveTo.checked }) : values
    }

    function loadForm(options, id) {
        connectionId = id ?? options.profileId ?? ""
        connectionName.text = options.profileName || ""
        showInMoveTo.checked = options.showInMoveTo !== false
        hostField.text = options.host || ""
        portField.text = options.port ? String(options.port) : "22"
        userField.text = options.user || ""
        authChoice.currentIndex = Math.max(0, authChoice.indexOfValue(options.auth || "password"))
        keyField.text = options.keyFile || ""
        folderField.text = options.folder || ""
        overwriteSwitch.checked = options.overwrite === true
        overwriteDownloadsSwitch.checked = options.overwriteDownloads === true
        afterChoice.currentIndex = Math.max(0, afterChoice.indexOfValue(options.afterUpload || "keep"))
        simultaneousChoice.currentIndex = Math.max(0, simultaneousChoice.indexOfValue(Number(options.simultaneous) || 1))
        replaceSwitch.checked = options.replaceDownloaded !== false
        removeDownloadedSwitch.checked = options.removeDownloaded !== false
        passwordField.text = ""
        passphraseField.text = ""
        notice = ""
        showAction = false
        dirty = false
        refreshSecrets()
    }

    function restoreConnection() {
        if (!multipleConnections)
            loadForm(saved)
        else {
            const existing = connections.find(entry => entry.profileId === connectionId) ?? connections[0]
            if (existing || saved.profiles === undefined)
                loadForm(existing ?? saved)
            else
                loadForm({}, nextConnectionId())
        }
    }

    function nextConnectionId() {
        return "p" + ((saved.profileSerial ?? 0) + 1)
    }

    function removeConnection() {
        if (!queryTransfers("status")) {
            notice = qsTr("Could not check the transfer queue. Try again before removing the connection.")
            return
        }
        if (transferState.submitting || (unfinishedTransfers > 0 && transferState.profileId === connectionId)) {
            notice = qsTr("Finish or cancel this connection's transfers before removing it.")
            return
        }
        if ((passwordSaved && !forgetSecret("password")) || (passphraseSaved && !forgetSecret("passphrase")))
            return
        if (!host.savePluginSettings(keepView({ profiles: connections.filter(entry => entry.profileId !== connectionId),
                                                profileSerial: saved.profileSerial ?? 0 }))) {
            notice = qsTr("Could not remove the connection.")
            return
        }
        restoreConnection()
        notice = qsTr("Connection removed.")
    }

    // Settings to save, with the window's remembered view carried over.
    function keepView(next) {
        return saved.view ? Object.assign({}, next, { view: saved.view }) : next
    }

    function save() {
        if (!supported)
            return false
        const values = form()
        if (multipleConnections && (values.profileName === "" || values.host === "" || values.user === "")) {
            notice = qsTr("Enter a connection name, server address, and user name.")
            return false
        }
        if (passwordField.text !== "") {
            if (!host.saveSecret(secretName("password"), passwordField.text)) {
                notice = qsTr("Could not save the password in the system keyring.")
                return false
            }
            passwordField.text = ""
        }
        if (passphraseField.text !== "") {
            if (!host.saveSecret(secretName("passphrase"), passphraseField.text)) {
                notice = qsTr("Could not save the passphrase in the system keyring.")
                return false
            }
            passphraseField.text = ""
        }
        let next = values
        if (multipleConnections) {
            const profiles = Array.from(connections)
            const index = profiles.findIndex(entry => entry.profileId === connectionId)
            if (index < 0)
                profiles.push(values)
            else
                profiles[index] = values
            const serial = connectionId === "" ? 0 : Number(connectionId.substring(1))
            next = { profiles, profileSerial: Math.max(saved.profileSerial ?? 0, serial) }
        }
        if (!host.savePluginSettings(keepView(next))) {
            notice = qsTr("Could not save the connection.")
            return false
        }
        refreshSecrets()
        dirty = false
        showAction = false
        notice = qsTr("Saved.")
        queryTransfers("simultaneous")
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
        if (!actionRunning && action.name === "download")
            downloaded()
        if (!actionRunning && action.name === "measure")
            measured()
        if (!actionRunning && action.name === "upload")
            uploaded()
        if (!actionRunning && action.name === "signin")
            queryTransfers("status")
    }

    function browseTo(path) {
        if (!canBrowse || actionRunning)
            return
        showSettings = false
        transfersPage = false
        browseError = ""
        lastBrowsedId = connectionId
        const options = form()
        options.browsePath = path
        options.browseHidden = browseHidden
        host.runUploadAction("browse", options)
    }

    function remoteBrowse(path) {
        if (!canBrowse || actionRunning)
            return false
        remoteBrowsing = true
        remoteBrowsePending = true
        remoteBrowseError = ""
        const options = form()
        options.browsePath = path
        options.browseHidden = false
        return host.runUploadAction("browse", options) !== false
    }

    function remoteBrowsed() {
        remoteBrowsePending = false
        if (!action.ok) {
            remoteBrowseError = action.text
            return
        }
        try {
            remoteListing = JSON.parse(action.text)
        } catch (error) {
            remoteBrowseError = qsTr("The server's answer could not be read.")
        }
    }

    // What the other computer sees while it browses: the folders in the folder last listed for it.
    readonly property var remoteFolderListing: {
        if (!remoteBrowsing)
            return null
        const shown = remoteListing
        const path = shown ? shown.path : ""
        return {
            path: path,
            parent: !shown || path === "/" ? "" : parentPath(path),
            folders: shown ? shown.entries.filter(entry => entry.folder)
                .map(entry => ({ name: entry.name, path: path === "/" ? "/" + entry.name : path + "/" + entry.name })) : [],
            more: !!shown && shown.more > 0,
            loading: remoteBrowsePending,
            problem: remoteBrowseError
        }
    }

    function browsed() {
        if (remoteBrowsePending)
            return remoteBrowsed()
        if (!action.ok) {
            browseError = action.text
            return
        }
        try {
            const next = JSON.parse(action.text)
            // Refreshing the same folder keeps what is still there ticked.
            const kept = {}
            if (listing && next.path === listing.path)
                for (const entry of next.entries)
                    if (picked[childPath(entry.name)])
                        kept[childPath(entry.name)] = true
            listing = next
            picked = kept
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

    // Sizes in MediaFlo's units (decimal GB or binary GiB) from MediaFlo 1.19.4; before that, as Courier showed them.
    readonly property string sizeUnits: theme.sizeUnits ?? ""
    function humanSize(bytes) {
        if (sizeUnits !== "" && typeof theme.sizeText === "function")
            return theme.sizeText(bytes)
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
        if (save())
            notice = qsTr("Uploads now go to %1.").arg(listing.path)
    }

    function handleMenu() {
        if (menuRequest.serial <= handledRequest)
            return
        handledRequest = menuRequest.serial
        if (menuRequest.id === "browse" && selectBrowseConnection())
            browseTo("")
        if (menuRequest.id === "transfers")
            openTransfers()
    }

    // The connection "Browse servers" opens: the Move to target when it is one of Courier's, else the one browsed
    // last, else the one in the form.
    function selectBrowseConnection() {
        if (multipleConnections) {
            const target = job.uploadSelected ? (job.uploadTarget ?? "") : null
            const entry = connections.find(item => item.profileId === target)
                ?? connections.find(item => item.profileId === lastBrowsedId)
                ?? connections.find(item => item.profileId === connectionId)
                ?? connections[0]
            if (entry && entry.profileId !== connectionId) {
                if (dirty) {
                    notice = qsTr("Save or discard your edits before browsing another connection.")
                    return false
                }
                loadForm(entry)
            }
        }
        if (!canBrowse) {
            notice = qsTr("Enter a server and user name, then save, to browse the server.")
            return false
        }
        return true
    }

    onConnectionIdChanged: {
        remoteListing = null
        remoteBrowsing = false
    }

    function switchBrowseConnection(entry) {
        if (!entry || entry.profileId === connectionId || dirty || actionRunning)
            return
        loadForm(entry)
        listing = null
        browseTo("")
    }

    function selectUploadConnection() {
        const entry = connections.find(item => item.profileId === (job.uploadTarget ?? "") && item.showInMoveTo)
        if (!entry)
            return false
        if (dirty && entry.profileId !== connectionId) {
            notice = qsTr("Save or discard your edits before browsing another connection.")
            return false
        }
        if (entry.profileId !== connectionId)
            loadForm(entry)
        return true
    }

    // The transfer queue: uploads and downloads Courier runs in the background, even with this window closed.
    readonly property bool showTransfers: transfersPage && !showSettings
    // Within the transfers view: the history of finished, failed and cancelled transfers, grouped by day.
    property bool showHistory: false
    property var transferState: ({ items: [], counts: {}, speed: "", signIn: "", finished: [], history: [], simultaneous: 1 })
    readonly property var transferHistory: transferState.history || []
    // The newest history time already seen, so only transfers that end while MediaFlo runs bring a message.
    property real seenHistory: -1
    property var picked: ({})
    readonly property bool canQueue: !!host && typeof host.queryUpload === "function"
    readonly property bool canDownload: canQueue && (typeof host.automationFolder === "function" || typeof host.defaultFolder === "function")
    readonly property var transferCounts: transferState.counts || ({})
    readonly property int activeTransfers: (transferCounts.queued || 0) + (transferCounts.running || 0)
    readonly property int unfinishedTransfers: activeTransfers + (transferCounts.paused || 0) + (transferCounts.failed || 0)
    readonly property int finishedTransfers: (transferCounts.done || 0) + (transferCounts.cancelled || 0)
    readonly property int pickedCount: Object.keys(picked).length
    readonly property bool downloadRunning: actionRunning && action.name === "download"

    function openTransfers() {
        showSettings = false
        transfersPage = true
        queryTransfers("status")
    }

    // Browse or the transfers, whichever shows, is where Courier opens next time.
    onTransfersPageChanged: if (!!host && canQueue && (layoutView.page === "transfers") !== transfersPage)
        saveView({ page: transfersPage ? "transfers" : "browse" })

    // The browser lists the server as it comes into view, unless it already has.
    function browseIfIdle() {
        if (browsing && !listing && canBrowse && !actionRunning && browseError === "")
            browseTo("")
    }


    function queryTransfers(name, extra) {
        if (!canQueue)
            return false
        const text = host.queryUpload(name, Object.assign({}, form(), extra || {}))
        if (text === "")
            return false
        try {
            transferState = JSON.parse(text)
        } catch (error) {
            return false
        }
        announceFinished()
        handOver()
        return true
    }

    // A short MediaFlo message when transfers end (MediaFlo 1.14.5 and later).
    function announceFinished() {
        const history = transferHistory
        const newest = history.reduce((latest, entry) => Math.max(latest, entry.time || 0), 0)
        if (seenHistory < 0 || typeof host.showMessage !== "function") {
            seenHistory = newest
            return
        }
        const fresh = history.filter(entry => (entry.time || 0) > seenHistory)
        seenHistory = Math.max(seenHistory, newest)
        // Wait until the queue is idle, so a batch brings one message instead of one per file.
        if (fresh.length === 0)
            return
        pendingAnnounce = pendingAnnounce.concat(fresh)
        if (activeTransfers > 0)
            return
        const ended = pendingAnnounce
        pendingAnnounce = []
        const count = (kind, state) => ended.filter(entry => entry.kind === kind && entry.state === state).length
        const failed = ended.filter(entry => entry.state === "failed").length
        const parts = [count("upload", "done") > 0 ? (count("upload", "done") === 1 ? qsTr("Uploaded 1 file") : qsTr("Uploaded %1 files").arg(count("upload", "done"))) : "",
                       count("download", "done") > 0 ? (count("download", "done") === 1 ? qsTr("Downloaded 1 file") : qsTr("Downloaded %1 files").arg(count("download", "done"))) : "",
                       failed > 0 ? qsTr("%1 failed").arg(failed) : ""].filter(part => part !== "")
        if (parts.length > 0)
            host.showMessage(parts.join(" · ") + ".", failed > 0 ? "bad" : "good", failed > 0 ? 6000 : 3500)
    }
    property var pendingAnnounce: []

    // Downloads that finished go to MediaFlo: Automation applies those in the folder it watches by itself, and the
    // rest are added to MediaFlo's file list.
    function handOver() {
        const files = transferState.finished || []
        if (files.length === 0)
            return
        const watched = typeof host.automationFolder === "function" ? host.automationFolder() : ""
        const adding = watched === "" ? files : files.filter(path => !path.startsWith(watched))
        if (adding.length > 0 && (typeof host.addFiles !== "function" || !host.addFiles(adding)))
            return
        queryTransfers("taken", { files: files })
    }

    function control(name, ids) {
        return queryTransfers(name, ids === undefined ? {} : { ids: ids })
    }

    function togglePick(name) {
        const path = childPath(name)
        const next = Object.assign({}, picked)
        if (next[path])
            delete next[path]
        else
            next[path] = true
        picked = next
    }

    function pickAll() {
        const next = {}
        for (const entry of entries)
            next[childPath(entry.name)] = true
        picked = next
    }

    function downloadFolder() {
        const watched = typeof host.automationFolder === "function" ? host.automationFolder() : ""
        return watched !== "" ? watched : typeof host.defaultFolder === "function" ? host.defaultFolder(true) : ""
    }

    // The folder downloads go to, without asking for one when MediaFlo has none.
    function knownDownloadFolder() {
        const watched = typeof host.automationFolder === "function" ? host.automationFolder() : ""
        return watched !== "" ? watched : typeof host.defaultFolder === "function" ? host.defaultFolder(false) : ""
    }

    function downloadOptions() {
        const folder = downloadTarget !== "" ? downloadTarget : downloadFolder()
        if (folder === "") {
            browseError = qsTr("Choose MediaFlo's default folder first: downloads go there to be processed.")
            return null
        }
        browseError = ""
        const options = form()
        options.downloadPaths = Object.keys(picked)
        options.downloadFolder = folder
        options.browseHidden = browseHidden
        return options
    }

    // Count what is picked, folders included, so the size can be confirmed before anything downloads.
    function measurePicked() {
        const options = downloadOptions()
        if (!options)
            return
        downloadSummary = null
        showAction = true
        host.runUploadAction("measure", options)
    }

    function measured() {
        showAction = false
        if (!action.ok) {
            browseError = action.text
            return
        }
        try {
            downloadSummary = JSON.parse(action.text)
        } catch (error) {
            browseError = qsTr("The server's answer could not be read.")
        }
    }

    function downloadPicked() {
        const options = downloadOptions()
        downloadSummary = null
        if (!options)
            return
        showAction = true
        host.runUploadAction("download", options)
    }

    function downloaded() {
        if (!action.ok) {
            browseError = action.text
            return
        }
        let answer = {}
        try {
            answer = JSON.parse(action.text)
        } catch (error) {
            return
        }
        picked = ({})
        downloadTarget = ""
        showAction = false
        reportQueued(answer.queued === 1 ? qsTr("Downloading 1 file to %1.").arg(answer.folder) : qsTr("Downloading %1 files to %2.").arg(answer.queued).arg(answer.folder))
    }

    // Pick just this row, as a right-click or double-click on a row that is not picked does.
    function pickOnly(name) {
        const next = {}
        next[childPath(name)] = true
        picked = next
    }

    function downloadTo() {
        if (typeof host.chooseFolder !== "function")
            return
        const folder = host.chooseFolder(qsTr("Download to"), downloadTarget || knownDownloadFolder())
        if (folder === "")
            return
        downloadTarget = folder
        measurePicked()
    }

    // Send uploads to a folder on the server from now on, as Upload here does for the folder browsed.
    function uploadTo(path) {
        folderField.text = path
        if (save())
            notice = qsTr("Uploads now go to %1.").arg(path)
    }

    // Files and folders dropped on the window upload to the folder browsed, or else the upload folder.
    readonly property bool canDropUpload: canQueue && canBrowse && !actionRunning && !dirty
    readonly property string dropFolder: browsing && !showTransfers && listing ? listing.path : folderField.text.trim()

    function uploadDropped(urls) {
        if (!canDropUpload)
            return false
        return uploadPaths(typeof host.localPaths === "function" ? host.localPaths(urls) : urls.map(url => url.toString()))
    }

    function uploadPaths(paths, folder) {
        if (!canDropUpload || paths.length === 0)
            return false
        const options = form()
        options.uploadPaths = paths
        options.uploadFolder = folder || (browsing && !showTransfers && listing ? listing.path : "")
        notice = ""
        showAction = true
        return host.runUploadAction("upload", options)
    }

    // Files other plugins send (MediaFlo 1.15.0 and later), uploaded to the upload folder only while the user lets
    // Courier accept them. They wait while Courier is busy or has unsaved settings.
    readonly property bool canAccept: job.receivesFiles === true && typeof host.setAcceptsFiles === "function"
    readonly property bool acceptsFiles: canAccept && job.acceptsFiles === true
    property int receivedSerial: 0
    property var receivedWaiting: []

    onJobChanged: {
        const received = job.receivedFiles
        if (received && received.serial !== receivedSerial) {
            receivedSerial = received.serial
            const paths = Array.from(received.paths ?? [])
            if (acceptsFiles && paths.length) {
                receivedWaiting = receivedWaiting.concat(paths)
                notice = (paths.length === 1 ? qsTr("%1 sent a file to upload.") : qsTr("%1 sent %2 files to upload.").arg("%1").arg(paths.length))
                    .arg(received.fromName || qsTr("A plugin"))
            }
        }
        if (receivedWaiting.length && canDropUpload) {
            const paths = receivedWaiting
            receivedWaiting = []
            if (!uploadPaths(paths, folderField.text.trim()))
                receivedWaiting = paths.concat(receivedWaiting)
        }
    }

    function uploadLocalPicked() {
        if (uploadPaths(Object.keys(localPicked)))
            localPicked = ({})
    }

    function downloadHere(folder) {
        if (!localListing || pickedCount === 0)
            return
        downloadTarget = folder || localListing.path
        measurePicked()
    }

    // Dragging a row to the other side of the split: local files upload, server files download. Picked rows travel
    // together. Dropping on a folder row sends them into that folder, anywhere else in the pane into the folder shown.
    property var paneDrag: null
    property var paneHover: null
    property point paneDragAt: Qt.point(0, 0)

    function paneDragItems() {
        if (!paneDrag)
            return []
        if (paneDrag.from === "local")
            return localPicked[paneDrag.entry.path] ? Object.keys(localPicked) : [paneDrag.entry.path]
        return picked[childPath(paneDrag.entry.name)] ? Object.keys(picked) : [childPath(paneDrag.entry.name)]
    }

    function paneDragText() {
        const items = paneDragItems()
        const what = items.length === 1 ? paneDrag.entry.name : qsTr("%n items", "", items.length)
        if (!paneHover)
            return what
        const into = paneHover.name || paneHover.folder.split(/[\\/]/).filter(part => part !== "").pop() || paneHover.folder
        return paneDrag.from === "local" ? qsTr("Upload %1 to %2").arg(what).arg(into)
                                         : qsTr("Download %1 to %2").arg(what).arg(into)
    }

    function paneTarget(point) {
        const toServer = paneDrag.from === "local"
        const pane = toServer ? serverPane : localPane
        const list = toServer ? files : localFiles
        if (!pane.visible || !pane.contains(pane.mapFromItem(root, point.x, point.y)))
            return null
        if (toServer ? !(canDropUpload && listing)
                     : !(canDownload && localListing && localListing.error === "" && !actionRunning))
            return null
        const at = list.mapFromItem(root, point.x, point.y)
        const row = list.contains(at) ? list.itemAt(at.x + list.contentX, at.y + list.contentY) : null
        if (row && row.modelData.folder)
            return { side: toServer ? "server" : "local", index: row.index, name: row.modelData.name,
                     folder: toServer ? childPath(row.modelData.name) : row.modelData.path }
        return { side: toServer ? "server" : "local", index: -1, name: "", folder: toServer ? listing.path : localListing.path }
    }

    // Called as a row's mouse moves; true once it has turned into a drag.
    function trackPaneDrag(from, entry, area, mouse) {
        if (!splitLocal || !area.pressed || !(mouse.buttons & Qt.LeftButton) || (from === "server" && !canDownload))
            return false
        if (!paneDrag) {
            if (Math.abs(mouse.x - area.pressAt.x) + Math.abs(mouse.y - area.pressAt.y) < 10)
                return false
            paneDrag = { from: from, entry: entry }
        }
        paneDragAt = area.mapToItem(root, mouse.x, mouse.y)
        paneHover = paneTarget(paneDragAt)
        return true
    }

    function finishPaneDrag() {
        const target = paneHover
        const items = paneDragItems()
        const from = paneDrag ? paneDrag.from : ""
        paneDrag = null
        paneHover = null
        if (!target)
            return
        if (from === "local") {
            if (uploadPaths(items, target.folder))
                localPicked = ({})
        } else {
            if (items.length === 1)
                pickOnly(items[0].split("/").pop())
            downloadHere(target.folder)
        }
    }

    // Say what was queued: beside the browser while both sides show, so they stay in view, else in the transfer list.
    function reportQueued(text) {
        notice = text
        if (splitLocal && browsing && typeof host.showMessage === "function")
            host.showMessage(text, "info", 3500)
        else
            openTransfers()
    }

    function saveView(changes) {
        return host.savePluginSettings(Object.assign({}, saved, { view: Object.assign({}, layoutView, changes) }))
    }

    function setSplitLocal(on) {
        if (on === splitLocal || !saveView({ split: on }))
            return
        if (on)
            showLocal()
        else {
            localPicked = ({})
            shrinkFromSplit()
        }
    }

    function showLocal() {
        growForSplit()
        loadLocal()
    }

    function loadLocal() {
        if (!localListing)
            openLocal(layoutView.localPath || "")
    }

    function openLocal(path) {
        let answer = null
        try {
            answer = JSON.parse(host.queryUpload("local", { localPath: path, browseHidden: browseHidden }))
        } catch (error) {
            answer = { path: path, parent: "", entries: [], more: 0, error: qsTr("The files on this computer could not be read.") }
        }
        if (!localListing || answer.path !== localListing.path)
            localPicked = ({})
        localListing = answer
        if (answer.error === "" && answer.path !== (layoutView.localPath || ""))
            saveView({ localPath: answer.path })
    }

    function toggleLocalPick(path) {
        const next = Object.assign({}, localPicked)
        if (next[path])
            delete next[path]
        else
            next[path] = true
        localPicked = next
    }

    // Widen a narrow window to fit both sides, and narrow it again when they close, unless it was resized since.
    function growForSplit() {
        if (typeof host.windowGeometry !== "function" || typeof host.resizeWindow !== "function")
            return
        const shape = host.windowGeometry()
        if (shape.state === "maximized" || shape.state === "fullScreen" || shape.width >= 1100)
            return
        const width = Math.min(shape.availableWidth, Math.max(1100, Math.round(shape.width * 1.8)))
        if (width <= shape.width)
            return
        grownFrom = shape.width
        grownTo = width
        host.resizeWindow(width, shape.height)
    }

    function shrinkFromSplit() {
        if (grownFrom <= 0 || typeof host.windowGeometry !== "function")
            return
        const shape = host.windowGeometry()
        if (Math.abs(shape.width - grownTo) <= 8 && shape.state !== "maximized" && shape.state !== "fullScreen")
            host.resizeWindow(grownFrom, shape.height)
        grownFrom = 0
    }

    onBrowsingChanged: {
        // Coming back to the browser keeps the window's size; only turning the split on widens it.
        if (browsing && splitLocal)
            loadLocal()
        browseIfIdle()
    }
    // Transfers that finished into a folder on screen refresh it: at once on this computer, and on the server when
    // the queue is idle or every few seconds during a long batch, since a listing there is a round trip.
    onTransferHistoryChanged: refreshAfterTransfers()

    function insideFolder(path, folder) {
        const clean = text => String(text || "").replace(/\\/g, "/").replace(/\/+$/, "")
        const base = clean(folder)
        return base !== "" || folder === "/" ? clean(path).startsWith(base + "/") : false
    }

    function refreshAfterTransfers() {
        const history = transferHistory
        const newest = history.reduce((latest, entry) => Math.max(latest, entry.time || 0), 0)
        if (seenBrowseHistory < 0) {
            seenBrowseHistory = newest
            return
        }
        const fresh = history.filter(entry => (entry.time || 0) > seenBrowseHistory && entry.state === "done")
        seenBrowseHistory = Math.max(seenBrowseHistory, newest)
        if (listing && fresh.some(entry => entry.kind === "upload" && insideFolder(entry.remote, listing.path)))
            serverStale = true
        if (splitLocal && localListing && fresh.some(entry => entry.kind === "download" && insideFolder(entry.local, localListing.path)))
            openLocal(localListing.path)
        if (!serverStale || !browsing || showTransfers || !listing || actionRunning)
            return
        if (activeTransfers > 0 && Date.now() - serverRefreshed < 3000)
            return
        serverStale = false
        serverRefreshed = Date.now()
        browseTo(listing.path)
    }

    function uploaded() {
        showAction = false
        if (!action.ok) {
            notice = action.text
            if (browsing)
                browseError = action.text
            return
        }
        let answer = {}
        try {
            answer = JSON.parse(action.text)
        } catch (error) {
            return
        }
        const failed = Object.keys(answer.errors || {}).length
        reportQueued((answer.queued === 1 ? qsTr("Uploading 1 file to %1.").arg(answer.folder) : qsTr("Uploading %1 files to %2.").arg(answer.queued).arg(answer.folder))
            + (failed > 0 ? " " + (failed === 1 ? qsTr("1 item was left out.") : qsTr("%1 items were left out.").arg(failed)) : ""))
    }

    function openBrowseMenu(entry) {
        if (entry && canDownload && !picked[childPath(entry.name)])
            pickOnly(entry.name)
        browseMenu.entry = entry
        browseMenu.popup()
    }

    function openTransferMenu(item) {
        transferMenu.transfer = item
        transferMenu.popup()
    }

    function fileUrl(path) {
        const slashed = path.replace(/\\/g, "/")
        const encoded = slashed.split("/").map(part => /^[A-Za-z]:$/.test(part) ? part : encodeURIComponent(part)).join("/")
        return slashed.startsWith("//") ? "file:" + encoded : slashed.startsWith("/") ? "file://" + encoded : "file:///" + encoded
    }

    function localParent(path) {
        const cut = Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\"))
        return cut <= 0 ? path : path.substring(0, cut)
    }

    function transferText(item) {
        if (item.state === "failed")
            return item.error
        if (item.state === "running" || item.state === "paused" || item.done > 0 && item.state === "queued")
            return qsTr("%1 of %2").arg(humanSize(item.done)).arg(humanSize(item.size)) + (item.speed ? " · " + item.speed : "")
        return item.size > 0 ? humanSize(item.size) : ""
    }

    function stateText(state) {
        return ({ queued: qsTr("Waiting"), running: qsTr("Sending"), paused: qsTr("Paused"), failed: qsTr("Failed"),
                  done: qsTr("Done"), cancelled: qsTr("Cancelled") })[state] || state
    }

    // The status level MediaFlo's StatusPill and StatusDot draw each transfer state in.
    function stateLevel(state) {
        return state === "failed" ? "bad" : state === "done" ? "good" : state === "paused" ? "warning"
               : state === "running" ? "info" : "muted"
    }

    // Remote control (MediaFlo 1.17.0 and later): the transfer queue, a few settings and the main actions, for
    // MediaFlo on the user's other computers. Connection names only: no server addresses, user names or secrets.
    readonly property bool canRemote: !!host && job.remoteControl === true && typeof host.setRemote === "function"
    property int handledRemote: 0
    readonly property bool remoteEditable: supported && !dirty
    readonly property string remoteConnectionName: {
        const entry = connections.find(item => item.profileId === connectionId)
        return entry && entry.profileName ? entry.profileName : ""
    }
    readonly property var remoteDescription: {
        const counts = transferCounts
        const parts = [(counts.running || 0) > 0 ? qsTr("Sending %1").arg(counts.running) : "",
                       (counts.queued || 0) > 0 ? qsTr("%1 waiting").arg(counts.queued) : "",
                       (counts.paused || 0) > 0 ? qsTr("%1 paused").arg(counts.paused) : "",
                       (counts.failed || 0) > 0 ? qsTr("%1 failed").arg(counts.failed) : "",
                       transferState.speed || ""].filter(part => part !== "")
        const summary = !supported || !canBrowse ? qsTr("Not set up yet")
            : (transferState.signIn ? qsTr("Waiting to sign in on this computer") + " · " : "")
              + (parts.length ? parts.join(" · ") : qsTr("No transfers"))
              + (remoteConnectionName !== "" ? " · " + remoteConnectionName : "")
        const settings = []
        if (multipleConnections && connections.length > 1)
            settings.push({ key: "connection", type: "choice", label: qsTr("Connection"), value: connectionId,
                            note: qsTr("The server that files sent from here go to"),
                            enabled: remoteEditable && !actionRunning,
                            options: connections.map((entry, index) => ({ value: entry.profileId,
                                label: entry.profileName || qsTr("Connection %1").arg(index + 1) })) })
        settings.push(
            job.remoteFolders === true
                ? { key: "folder", type: "folder", label: qsTr("Upload folder"), value: folderField.text,
                    placeholder: qsTr("The home folder"), enabled: remoteEditable, browse: canBrowse,
                    listing: remoteFolderListing }
                : { key: "folder", type: "text", label: qsTr("Upload folder"), value: folderField.text,
                    placeholder: qsTr("The home folder"), enabled: remoteEditable },
            { key: "simultaneous", type: "choice", label: qsTr("Files at a time"),
              value: String(simultaneousChoice.currentValue || 1), enabled: remoteEditable,
              options: [1, 2, 3, 4, 5].map(count => ({ value: String(count),
                  label: count === 1 ? qsTr("One at a time") : qsTr("%1 at a time").arg(count) })) },
            { key: "overwrite", type: "switch", label: qsTr("Replace files already on the server"),
              value: overwriteSwitch.checked, enabled: remoteEditable },
            { key: "afterUpload", type: "choice", label: qsTr("After uploading"),
              value: afterChoice.currentValue || "keep", enabled: remoteEditable,
              options: [{ value: "keep", label: qsTr("Keep the files on this computer") },
                        { value: "delete", label: qsTr("Delete them from this computer") }] })
        return {
            summary: summary,
            items: (transferState.items || []).slice(0, 500).map(item => ({
                id: String(item.id),
                title: item.name,
                detail: item.state === "failed" && item.error ? item.error
                        : item.kind === "download" ? qsTr("Download to %1").arg(localParent(item.local))
                        : qsTr("Upload to %1").arg(parentPath(item.remote)),
                status: stateText(item.state) + (item.speed ? " · " + item.speed : ""),
                level: ({ failed: "bad", done: "good", paused: "warning", running: "info" })[item.state] || "muted",
                progress: item.state === "done" ? 1 : item.size > 0 && (item.done > 0 || item.state === "running")
                          ? Math.min(1, item.done / item.size) : undefined
            })),
            settings: settings,
            actions: [
                { key: "send", label: qsTr("Send files"), pick: "files", primary: true, enabled: canDropUpload,
                  note: qsTr("Upload files from this computer to the upload folder") },
                { key: "sendFolder", label: qsTr("Send a folder"), pick: "folder", enabled: canDropUpload,
                  note: qsTr("Upload a folder from this computer, with everything in it") },
                { key: "retry", label: qsTr("Resume or retry"), items: true, enabled: canQueue,
                  note: qsTr("Resume the selected paused transfers and retry the failed ones") },
                { key: "remove", label: qsTr("Remove"), items: true, danger: true, enabled: canQueue,
                  confirm: qsTr("Remove the selected transfers? Unfinished ones are cancelled.") },
                { key: "pauseAll", label: qsTr("Pause all"), enabled: canQueue && activeTransfers > 0 },
                { key: "resumeAll", label: qsTr("Resume all"),
                  enabled: canQueue && (transferCounts.paused || 0) + (transferCounts.failed || 0) > 0,
                  note: qsTr("Resume paused transfers and retry failed ones") },
                { key: "cancelAll", label: qsTr("Cancel all"), danger: true, enabled: canQueue && unfinishedTransfers > 0,
                  confirm: qsTr("Cancel every unfinished transfer?") },
                { key: "clear", label: qsTr("Clear finished"), enabled: canQueue && finishedTransfers > 0,
                  confirm: qsTr("Remove the finished and cancelled transfers from the list?") }
            ]
        }
    }
    onRemoteDescriptionChanged: if (canRemote) host.setRemote(remoteDescription)
    // Requests are read when MediaFlo's state changes, not from a binding on it: what a request changes in that state
    // would otherwise be lost in the binding's own update.
    Connections {
        target: root.canRemote ? root.host : null
        function onChanged() { root.handleRemote(root.host.state) }
    }

    // Which of the transfers with these remote ids are in these states.
    function remoteIds(ids, states) {
        return (transferState.items || []).filter(item => ids.indexOf(String(item.id)) >= 0 && states.includes(item.state))
                                          .map(item => item.id)
    }

    // A remote request, done as the window's own controls do it, answered at once.
    function handleRemote(state) {
        const request = state.remoteRequest
        if (!canRemote || !request || request.serial <= handledRemote)
            return
        handledRemote = request.serial
        const answer = (ok, message) => host.remoteDone(request.serial, ok, message || "")
        const busy = qsTr("Courier could not change the transfers. Try again in a moment.")
        if (request.kind === "browse") {
            if (request.key !== "folder" || !canBrowse)
                return answer(false, qsTr("Set up Courier's server on this computer first."))
            if (!remoteBrowse(request.value || folderField.text.trim()))
                return answer(false, qsTr("Courier is busy. Try again when it has finished."))
            return answer(true, "")
        }
        if (request.kind === "setting") {
            if (request.key === "folder")
                remoteBrowsing = false
            if (!remoteEditable)
                return answer(false, qsTr("Courier has unsaved changes on this computer. Save or discard them there first."))
            if (request.key === "connection") {
                const entry = connections.find(item => item.profileId === request.value)
                if (!entry || actionRunning)
                    return answer(false, qsTr("Courier cannot switch connections now."))
                if (browsing)
                    switchBrowseConnection(entry)
                else if (entry.profileId !== connectionId)
                    loadForm(entry)
                return answer(true, "")
            }
            if (request.key === "folder")
                folderField.text = request.value.trim()
            else if (request.key === "simultaneous")
                simultaneousChoice.currentIndex = Math.max(0, simultaneousChoice.indexOfValue(Number(request.value)))
            else if (request.key === "overwrite")
                overwriteSwitch.checked = request.value === true
            else if (request.key === "afterUpload")
                afterChoice.currentIndex = Math.max(0, afterChoice.indexOfValue(request.value))
            if (!save()) {
                const problem = notice
                restoreConnection()
                return answer(false, problem)
            }
            return answer(true, "")
        }
        if (request.key === "send" || request.key === "sendFolder") {
            const folder = folderField.text.trim() || (browsing && listing ? listing.path : "")
            if (!uploadPaths(request.paths, folderField.text.trim()))
                return answer(false, actionRunning ? qsTr("Courier is busy. Try again when it has finished.")
                                                    : notice || qsTr("Courier could not start the upload."))
            const what = request.paths.length === 1 ? request.paths[0].split(/[\\/]/).filter(part => part !== "").pop()
                                                     : qsTr("%1 items").arg(request.paths.length)
            return answer(true, folder !== "" ? qsTr("Sending %1 to %2.").arg(what).arg(folder)
                                              : qsTr("Sending %1 to the home folder.").arg(what))
        }
        if (request.key === "retry") {
            const ids = remoteIds(request.items, ["paused", "failed"])
            if (ids.length === 0)
                return answer(false, qsTr("None of those transfers is paused or failed."))
            return control("resume", ids) ? answer(true, "") : answer(false, busy)
        }
        if (request.key === "remove") {
            const unfinished = remoteIds(request.items, ["queued", "running", "paused", "failed"])
            const finished = remoteIds(request.items, ["done", "cancelled"])
            if ((unfinished.length && !control("cancel", unfinished)) || (finished.length && !control("clear", finished)))
                return answer(false, busy)
            return answer(true, "")
        }
        const names = { pauseAll: "pause", resumeAll: "resume", cancelAll: "cancel", clear: "clear" }
        if (names[request.key] !== undefined)
            return control(names[request.key]) ? answer(true, "") : answer(false, busy)
        answer(false, "")
    }

    Timer {
        id: transferPoll
        interval: root.activeTransfers > 0 || root.showTransfers ? 700 : 4000
        running: root.canQueue
        repeat: true
        triggeredOnStart: true
        onTriggered: root.queryTransfers("status")
    }

    onMenuRequestChanged: handleMenu()

    Component.onCompleted: {
        restoreConnection()
        if (multipleConnections && job.uploadSelected)
            selectUploadConnection()
        if (!supported || !canBrowse)
            showSettings = true
        else if (canQueue && layoutView.page === "transfers")
            openTransfers()
        handleMenu()
        if (canRemote)
            host.setRemote(remoteDescription)
        if (browsing && splitLocal)
            loadLocal()
        browseIfIdle()
    }

    // An empty list: an icon, a title and a hint, centered in the list, and a button when there is something to do
    // about it. While files are dragged over the window it becomes the drop target.
    component ZeroState: Item {
        id: zero
        property string iconName: ""
        property string title: ""
        property string hint: ""
        property bool busy: false
        property string actionText: ""
        property string actionIcon: ""
        signal activated()
        readonly property bool dropping: visible && uploadDrop.welcome
        readonly property string dropTitle: qsTr("Drop to upload to %1").arg(root.dropFolder || qsTr("the upload folder"))
        // MediaFlo 1.14.6 and later draw this with their own EmptyState. Naming dropTarget makes creating it fail on
        // older versions, which lack the drop properties, so the copy below stays for them.
        property Item shared: null
        readonly property bool useShared: shared !== null
        anchors.fill: parent
        function find(item, name) {
            for (const child of item.children) {
                if (child.objectName === name)
                    return child
                const inside = find(child, name)
                if (inside)
                    return inside
            }
            return null
        }
        Component.onCompleted: {
            try {
                shared = Qt.createQmlObject("import MediaFlo.PluginControls 1.0; EmptyState { anchors.fill: parent; dropTarget: false; ActionButton { objectName: \"zeroAction\"; primary: true } }",
                                            zero, "CourierZeroState")
                shared.visible = Qt.binding(() => zero.useShared)
                shared.dropping = Qt.binding(() => zero.dropping)
                shared.dropColor = Qt.binding(() => theme.accent)
                shared.iconName = Qt.binding(() => zero.iconName)
                shared.title = Qt.binding(() => zero.title)
                shared.busy = Qt.binding(() => zero.busy)
                shared.dropTitle = Qt.binding(() => zero.dropTitle)
                shared.hint = Qt.binding(() => zero.hint)
                const button = find(shared, "zeroAction")
                button.objectName = Qt.binding(() => zero.objectName + "Action")
                button.text = Qt.binding(() => zero.actionText)
                button.iconName = Qt.binding(() => zero.actionIcon)
                button.visible = Qt.binding(() => zero.actionText !== "")
                button.clicked.connect(() => zero.activated())
            } catch (error) {
                if (shared) shared.destroy()
                shared = null
            }
        }
        Rectangle {
            anchors.fill: parent
            visible: zero.dropping && !zero.useShared
            radius: 12 * theme.corner
            color: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.12)
            border.width: 2
            border.color: theme.accent
        }
        Column {
            anchors.centerIn: parent
            visible: !zero.useShared
            width: Math.min(parent.width - 48, 380)
            spacing: 8
            scale: zero.dropping ? 1.04 : 1
            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutQuad } }
            Glyph {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: !zero.busy
                iconName: zero.dropping ? "export" : zero.iconName
                ink: zero.dropping ? theme.accent : theme.muted
                width: 32
                height: 32
            }
            MediaProgressBar {
                anchors.horizontalCenter: parent.horizontalCenter
                width: 140
                visible: zero.busy
                indeterminate: true
                Accessible.name: zero.title
            }
            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: zero.dropping ? zero.dropTitle : zero.title
                color: theme.text
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                visible: !zero.dropping && zero.hint !== ""
                text: zero.hint
                color: theme.muted
                font.pixelSize: 13
            }
            ActionButton {
                objectName: zero.objectName + "Action"
                anchors.horizontalCenter: parent.horizontalCenter
                visible: !zero.dropping && zero.actionText !== ""
                primary: true
                text: zero.actionText
                iconName: zero.actionIcon
                onClicked: zero.activated()
            }
        }
    }

    // The checkbox of a file row, here and on This computer's side.
    component RowCheck: CheckBox {
        padding: 0
        indicator: Rectangle {
            implicitWidth: 18
            implicitHeight: 18
            radius: 4 * theme.corner
            color: parent.checked ? theme.accent : "transparent"
            border.color: parent.checked ? theme.accent : theme.border
            border.width: 1.5
            Glyph {
                anchors.centerIn: parent
                width: 12
                height: 12
                visible: parent.parent.checked && drawing !== ""
                iconName: "check"
                ink: theme.accentText
            }
        }
    }

    // A row of buttons that drop their labels together, and only when they stop fitting (Settings → Button labels).
    // `reserve` is the room the stretching items in the row, such as a path or a summary, need as a least.
    component FitRow: RowLayout {
        id: fit
        property real reserve: 0
        readonly property real labelledWidth: {
            let total = reserve
            let shown = 0
            for (const child of children) {
                if (!child.visible)
                    continue
                shown++
                if (child.labelledWidth !== undefined)
                    total += child.labelledWidth
                else if (!child.Layout.fillWidth)
                    total += child.Layout.preferredWidth > 0 ? child.Layout.preferredWidth : child.implicitWidth
            }
            return total + Math.max(0, shown - 1) * spacing
        }
        readonly property bool roomy: width >= labelledWidth
    }

    // MediaFlo's StatusPill, with its dot breathing while `working`, as MediaFlo's own pills do.
    component WorkPill: StatusPill {
        id: workPill
        property bool working: false
        SequentialAnimation on opacity {
            running: workPill.working && workPill.visible
            loops: Animation.Infinite
            onRunningChanged: if (!running) workPill.opacity = 1
            NumberAnimation { to: 0.5; duration: 700; easing.type: Easing.InOutSine }
            NumberAnimation { to: 1; duration: 700; easing.type: Easing.InOutSine }
        }
    }

    // One fact about a download: a muted label over the value in bold, and a badge such as Not enough beside the label.
    component FactTile: Rectangle {
        id: factTile
        property string label: ""
        property string value: ""
        property string tip: ""
        property string badge: ""
        property string badgeLevel: "warning"
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.preferredWidth: 1
        Layout.minimumWidth: 0
        implicitHeight: factColumn.implicitHeight + 16
        radius: 8 * theme.corner
        color: theme.sunken
        Accessible.role: Accessible.StaticText
        Accessible.name: label + ": " + value + (badge ? ", " + badge : "")
        Accessible.description: tip
        HoverHandler { id: factHover }
        ToolTip.visible: factHover.hovered && factTile.tip !== ""
        ToolTip.delay: 400
        ToolTip.text: factTile.tip
        ColumnLayout {
            id: factColumn
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 8 }
            spacing: 4
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: factTile.label
                    color: theme.muted
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
                StatusPill {
                    visible: factTile.badge !== ""
                    Layout.preferredHeight: 18
                    label: factTile.badge
                    level: factTile.badgeLevel
                }
            }
            Text {
                Layout.fillWidth: true
                text: factTile.value || "\u2014"
                color: theme.text
                font.pixelSize: 13
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
            }
        }
    }

    // A row of FactTiles, four across when there's room.
    component FactGrid: GridLayout {
        property var facts: []
        Layout.fillWidth: true
        columns: width >= 640 ? 4 : width >= 300 ? 2 : 1
        columnSpacing: 8
        rowSpacing: 8
        uniformCellWidths: true
        Repeater {
            model: parent.facts
            delegate: FactTile {
                required property var modelData
                objectName: "fact_" + (modelData.key || "")
                label: modelData.label
                value: modelData.value
                tip: modelData.tip || ""
                badge: modelData.badge || ""
                badgeLevel: modelData.badgeLevel || "warning"
            }
        }
    }

    // "Saved in the system keyring" beside a secret's label, with a way to forget it.
    component SavedSecret: RowLayout {
        id: secret
        property bool shown: false
        signal forget()
        visible: shown
        spacing: 6
        Glyph { iconName: "check"; ink: theme.good; width: 12; height: 12 }
        Text {
            text: qsTr("Saved in the system keyring")
            color: theme.muted
            font.pixelSize: 12
        }
        Text {
            text: qsTr("Forget")
            color: theme.accent
            font.pixelSize: 12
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
            Layout.margins: 16
            Layout.bottomMargin: 10
            spacing: 10
            Image {
                objectName: "courierLogo"
                Layout.preferredWidth: 36
                Layout.preferredHeight: 36
                source: Qt.resolvedUrl("logo.svg")
                sourceSize: Qt.size(72, 72)
                smooth: true
                Accessible.name: qsTr("Courier logo")
            }
            ColumnLayout {
                Layout.minimumWidth: 0
                spacing: 1
                RowLayout {
                    spacing: 8
                    Text {
                        text: qsTr("Courier")
                        color: theme.text
                        // The plugin's name as TME and MediaFlo show theirs: bold, a size below MediaFlo's own title.
                        font.pixelSize: 22
                        font.weight: Font.Bold
                    }
                    Rectangle {
                        objectName: "courierBeta"
                        Layout.alignment: Qt.AlignVCenter
                        implicitWidth: betaText.implicitWidth + 12
                        implicitHeight: 16
                        radius: 4 * theme.corner
                        color: Qt.rgba(theme.orange.r, theme.orange.g, theme.orange.b, 0.16)
                        ToolTip.visible: betaMouse.containsMouse
                        ToolTip.text: qsTr("Courier is a release candidate, so keep a copy of anything important until you trust it.")
                        ToolTip.delay: 300
                        Accessible.name: qsTr("Release candidate")
                        Text {
                            id: betaText
                            anchors.centerIn: parent
                            text: qsTr("RC")
                            color: theme.orange
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            font.letterSpacing: 0.6
                        }
                        MouseArea { id: betaMouse; anchors.fill: parent; hoverEnabled: true }
                    }
                    // Works with MediaFlo Remote, on the user's other computers and in the phone app.
                    Rectangle {
                        id: remoteBadge
                        objectName: "remoteBadge"
                        visible: typeof root.host?.setRemote === "function"
                        implicitWidth: remoteText.implicitWidth + 12
                        implicitHeight: 16
                        width: implicitWidth
                        height: implicitHeight
                        radius: 4 * theme.corner
                        color: Qt.rgba(theme.remote.r, theme.remote.g, theme.remote.b, 0.16)
                        Accessible.role: Accessible.StaticText
                        Accessible.name: qsTr("Works with MediaFlo Remote")
                        Text {
                            id: remoteText
                            anchors.centerIn: parent
                            text: qsTr("REMOTE")
                            color: theme.remote
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            font.letterSpacing: 0.6
                        }
                        ToolTip.visible: remoteMouse.containsMouse
                        ToolTip.delay: 300
                        ToolTip.text: qsTr("Works with MediaFlo Remote: see and control %1 from your other computers and the MediaFlo Remote phone app. Turn it on in MediaFlo's Settings → Remote access.").arg("Courier")
                        MouseArea { id: remoteMouse; anchors.fill: parent; hoverEnabled: true }
                    }
                }
                Text {
                    objectName: "courierTagline"
                    Layout.minimumWidth: 0
                    text: qsTr("Sorted here. Delivered there.")
                    color: theme.muted
                    font.pixelSize: 12
                }
            }
            Item { Layout.fillWidth: true }
            Rectangle {
                id: target
                objectName: "courierTarget"
                // Where there is room the target is written out; in a narrow window it moves to the tooltip.
                readonly property bool written: root.width >= 900
                Layout.fillWidth: written
                Layout.minimumWidth: written ? 140 : implicitWidth
                Layout.preferredWidth: implicitWidth
                Layout.maximumWidth: written ? 330 : implicitWidth
                implicitWidth: targetRow.implicitWidth + 20
                implicitHeight: 30
                radius: 8 * theme.corner
                color: "transparent"
                border.width: 1
                border.color: theme.border
                Accessible.name: qsTr("SFTP") + " " + root.targetText
                HoverHandler { id: targetHover }
                ToolTip.visible: targetHover.hovered && (!target.written || targetLabel.truncated)
                ToolTip.delay: 400
                ToolTip.text: root.targetText
                RowLayout {
                    id: targetRow
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8
                    StatusPill {
                        objectName: "courierSftp"
                        Layout.preferredHeight: 18
                        level: "remote"
                        label: qsTr("SFTP")
                    }
                    Text {
                        id: targetLabel
                        Layout.fillWidth: true
                        visible: target.written
                        text: root.targetText
                        color: theme.text
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        elide: Text.ElideMiddle
                    }
                }
            }

            ActionButton {
                objectName: "transfersButton"
                visible: root.canQueue
                text: root.unfinishedTransfers > 0 ? qsTr("Transfers (%1)").arg(root.unfinishedTransfers) : qsTr("Transfers")
                iconName: "import"
                primary: root.showTransfers
                tip: root.transferState.speed !== "" ? root.transferState.speed : qsTr("Transfers")
                onClicked: root.showTransfers ? root.transfersPage = false : root.openTransfers()
            }

            ActionButton {
                objectName: "courierSettings"
                iconName: "settings"
                primary: root.showSettings
                tip: root.showSettings ? (root.transfersPage ? qsTr("Back to the transfers") : qsTr("Back to the server"))
                                       : qsTr("Settings")
                Accessible.name: tip
                onClicked: root.showSettings = !root.showSettings
            }

            AboutButton {
                objectName: "courierAbout"
                license: "MIT"
                Text {
                    objectName: "courierDisclaimer"
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    color: theme.muted
                    font.pixelSize: 12
                    text: qsTr("Courier is provided on a best-effort basis, with no warranty. It uploads, downloads, and replaces files on your server, and can delete them from this computer once they are sent. Back up your media before using it. The authors accept zero liability for lost, damaged, overwritten, or incomplete files, or any other loss from using this plugin.")
                }
            }

            ActionButton {
                id: sizeButton
                objectName: "windowSizeButton"
                implicitWidth: 30
                implicitHeight: 30
                padding: 0
                leftPadding: 0
                rightPadding: 0
                iconName: root.job.fullScreen || root.job.maximized ? "collapse" : "expand"
                Accessible.name: qsTr("Window size")
                Accessible.role: Accessible.ButtonMenu
                tip: windowMenu.visible ? "" : qsTr("Window size")
                enabled: !!root.host
                onClicked: windowMenu.visible ? windowMenu.close() : windowMenu.open()

                Popup {
                    id: windowMenu
                    objectName: "windowSizeMenu"
                    y: sizeButton.height + 4
                    x: sizeButton.width - width
                    width: 200
                    padding: 6
                    focus: true
                    background: Rectangle {
                        radius: 10 * theme.corner
                        color: theme.panel
                        border.color: theme.border
                    }
                    contentItem: Column {
                        spacing: 2
                        Repeater {
                            model: root.windowSizes
                            delegate: ItemDelegate {
                                id: sizeChoice
                                required property var modelData
                                objectName: "windowSize_" + modelData.value
                                readonly property bool current: root.windowSize === modelData.value
                                width: windowMenu.availableWidth
                                implicitHeight: 32
                                leftPadding: 8
                                rightPadding: 10
                                Accessible.role: Accessible.MenuItem
                                Accessible.name: modelData.label
                                Accessible.checkable: true
                                Accessible.checked: current
                                onClicked: {
                                    windowMenu.close()
                                    root.setWindowSize(modelData.value)
                                }
                                contentItem: RowLayout {
                                    spacing: 8
                                    Item {
                                        implicitWidth: 14
                                        implicitHeight: 14
                                        Glyph {
                                            anchors.fill: parent
                                            visible: sizeChoice.current && drawing !== ""
                                            iconName: "check"
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: sizeChoice.modelData.label
                                        color: theme.text
                                        font.pixelSize: 13
                                        font.weight: sizeChoice.current ? Font.DemiBold : Font.Normal
                                    }
                                    Hint {
                                        Layout.fillWidth: false
                                        visible: text !== ""
                                        text: sizeChoice.modelData.shortcut ?? ""
                                    }
                                }
                                background: Rectangle {
                                    radius: 6 * theme.corner
                                    color: sizeChoice.hovered || sizeChoice.visualFocus ? theme.raised : "transparent"
                                }
                            }
                        }
                    }
                }
                contentItem: Item {
                    Glyph {
                        anchors.centerIn: parent
                        width: 14
                        height: 14
                        iconName: sizeButton.iconName
                        ink: sizeButton.ink
                        Accessible.ignored: true
                    }
                }
            }
        }

        Rectangle { Layout.fillWidth: true; implicitHeight: 1; color: theme.border }

        // While browsing, testing or signing in: what it's doing, and how far along.
        Rectangle {
            objectName: "courierProgress"
            Layout.fillWidth: true
            visible: root.stripped
            implicitHeight: progressColumn.implicitHeight + 20
            color: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.07)
            ColumnLayout {
                id: progressColumn
                anchors { fill: parent; leftMargin: 16; rightMargin: 16; topMargin: 10; bottomMargin: 10 }
                spacing: 6
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    WorkPill {
                        objectName: "courierProgressPill"
                        Layout.preferredHeight: 22
                        working: root.stripped
                        level: "info"
                        label: root.action.name === "browse" ? qsTr("Browsing") : root.action.name === "test" ? qsTr("Testing")
                               : root.action.name === "signin" ? qsTr("Signing in") : qsTr("Working")
                    }
                    Text {
                        objectName: "courierProgressText"
                        Layout.fillWidth: true
                        text: root.action.text || qsTr("Starting…")
                        color: theme.text
                        font.pixelSize: 12
                        elide: Text.ElideMiddle
                    }
                    Text {
                        visible: root.actionProgress >= 0
                        text: qsTr("%1 %").arg(Math.round(Math.max(0, root.actionProgress) * 100))
                        color: theme.muted
                        font.pixelSize: 12
                        font.features: { "tnum": 1 }
                    }
                }
                MediaProgressBar {
                    Layout.fillWidth: true
                    from: 0
                    to: 1
                    value: Math.max(0, root.actionProgress)
                    indeterminate: root.actionProgress <= 0
                    Accessible.name: qsTr("Progress")
                }
            }
        }

        Shortcut {
            sequence: "F11"
            enabled: !!root.host
            onActivated: root.host.toggleFullScreen()
        }
        // Keys for the browser and the transfer list, only while each is showing, so the settings' fields keep theirs.
        Shortcut {
            sequences: ["Backspace", "Alt+Up"]
            enabled: root.browsing && !root.showTransfers && !!root.listing && root.listing.path !== "/" && !root.actionRunning
            onActivated: root.browseTo(root.parentPath(root.listing.path))
        }
        Shortcut {
            sequence: "F5"
            enabled: (root.browsing || root.showTransfers) && !root.actionRunning
            onActivated: root.showTransfers ? root.queryTransfers("status") : root.browseTo(root.listing ? root.listing.path : "")
        }
        Shortcut {
            sequence: "Ctrl+A"
            enabled: root.browsing && !root.showTransfers && root.canDownload && root.entries.length > 0 && !root.actionRunning
            onActivated: root.pickAll()
        }
        Shortcut {
            sequences: ["Ctrl+D", "Return", "Enter"]
            enabled: root.browsing && !root.showTransfers && root.canDownload && root.pickedCount > 0 && !root.actionRunning
            onActivated: root.downloadSummary ? (root.downloadSummary.files > 0 && root.downloadPicked()) : root.measurePicked()
        }
        Shortcut {
            sequence: "Escape"
            enabled: root.browsing && !root.showTransfers && !!root.downloadSummary
            onActivated: root.downloadSummary = null
        }
        Shortcut {
            sequence: "Ctrl+,"
            onActivated: root.showSettings = !root.showSettings
        }

        Flickable {
            id: view
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: cards.implicitHeight + 36
            visible: root.showSettings
            enabled: root.supported
            ScrollBar.vertical: MediaScrollBar {}
            FastWheel { flickable: view }

            ColumnLayout {
                id: cards
                x: 18
                y: 18
                width: Math.min(view.width - 36, 820)
                spacing: 14

                ActionButton {
                    objectName: "backButton"
                    text: root.transfersPage ? qsTr("Back to the transfers") : qsTr("Back to the server")
                    iconName: "undo"
                    onClicked: root.showSettings = false
                }

                // Whether applied files go to this server, as MediaFlo marks states: a pill, then what to do.
                ColumnLayout {
                    objectName: "courierBanner"
                    Layout.fillWidth: true
                    spacing: 6
                    StatusPill {
                        objectName: "courierBannerPill"
                        level: !root.supported ? "bad" : root.selectedForUpload ? "remote" : "muted"
                        label: !root.supported ? qsTr("Needs a newer MediaFlo")
                               : root.selectedForUpload ? qsTr("Applied files upload to this server")
                               : qsTr("Not in use yet")
                    }
                    Hint {
                        text: !root.supported ? qsTr("Update MediaFlo to upload files with Courier.")
                              : root.selectedForUpload ? qsTr("To keep files on this computer instead, click the SFTP target beside Upload to in MediaFlo's main window and pick This computer.")
                              : qsTr("Click the target beside Move to in MediaFlo's main window and pick the SFTP server.")
                    }
                }

                Card {
                    visible: root.multipleConnections
                    title: qsTr("Connections")
                    description: qsTr("Save named SFTP connections and choose which ones appear in MediaFlo's Move to menu.")
                    FormSelect {
                        id: connectionPicker
                        Layout.fillWidth: true
                        model: root.connections
                        textRole: "profileName"
                        valueRole: "profileId"
                        currentIndex: model.findIndex(entry => entry.profileId === root.connectionId)
                        Accessible.name: qsTr("Saved connection")
                        enabled: !root.dirty && !root.actionRunning && count > 0
                        onActivated: root.loadForm(model[currentIndex])
                    }
                    RowLayout {
                        ActionButton {
                            text: qsTr("Add connection")
                            enabled: !root.dirty && !root.actionRunning
                            onClicked: {
                                root.loadForm({}, root.nextConnectionId())
                                root.dirty = true
                                connectionName.forceActiveFocus()
                            }
                        }
                        ActionButton {
                            text: qsTr("Discard edits")
                            visible: root.dirty
                            enabled: !root.actionRunning
                            onClicked: root.restoreConnection()
                        }
                        ActionButton {
                            text: qsTr("Remove connection")
                            danger: true
                            enabled: !root.dirty && !root.actionRunning && connectionPicker.currentIndex >= 0
                            onClicked: removeDialog.open()
                        }
                    }
                    Labeled {
                        label: qsTr("Connection name")
                        FormTextField {
                            id: connectionName
                            Accessible.name: qsTr("Connection name")
                            maximumLength: 60
                            onTextEdited: root.dirty = true
                        }
                    }
                    FormSwitch {
                        id: showInMoveTo
                        text: qsTr("Show in MediaFlo's Move to menu")
                        onToggled: root.dirty = true
                    }
                    Popup {
                        id: removeDialog
                        objectName: "removeConnectionPopup"
                        parent: Overlay.overlay
                        anchors.centerIn: parent
                        width: Math.min(400, root.width - 40)
                        modal: true
                        focus: true
                        padding: 18
                        background: Rectangle {
                            radius: 10 * theme.corner
                            color: theme.panel
                            border.color: theme.border
                        }
                        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.35) }
                        contentItem: ColumnLayout {
                            spacing: 10
                            RowLayout {
                                spacing: 10
                                Glyph { iconName: "trash"; ink: theme.bad }
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Remove “%1”?").arg(connectionName.text.trim() || hostField.text.trim() || qsTr("this connection"))
                                    color: theme.text
                                    font.pixelSize: 15
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("This removes the saved connection and its password or passphrase. Files already on the server, and transfers in the queue, are not touched.")
                                color: theme.muted
                                font.pixelSize: 12
                                lineHeight: 1.15
                                wrapMode: Text.WordWrap
                            }
                            RowLayout {
                                Layout.topMargin: 6
                                Layout.alignment: Qt.AlignRight
                                spacing: 8
                                ActionButton {
                                    id: keepConnection
                                    objectName: "keepConnectionButton"
                                    text: qsTr("Cancel")
                                    focus: true
                                    onClicked: removeDialog.close()
                                }
                                ActionButton {
                                    objectName: "confirmRemoveConnection"
                                    text: qsTr("Remove")
                                    iconName: "trash"
                                    danger: true
                                    onClicked: {
                                        removeDialog.close()
                                        root.removeConnection()
                                    }
                                }
                            }
                        }
                        onOpened: keepConnection.forceActiveFocus()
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
                                    onTextEdited: root.dirty = true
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
                                    onTextEdited: root.dirty = true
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
                                    onTextEdited: root.dirty = true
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
                    ActionButton {
                        objectName: "forgetKeyButton"
                        text: qsTr("Forget server key")
                        iconName: "trash"
                        danger: true
                        enabled: root.supported && !root.actionRunning
                        onClicked: root.runAction("forget", "")
                    }
                    Hint {
                        text: qsTr("Use this only when you know the server's key changed, such as after reinstalling it.")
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
                                onTextEdited: root.dirty = true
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
                                onActivated: root.dirty = true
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
                            onTextEdited: root.dirty = true
                        }
                        SavedSecret {
                            shown: root.passwordSaved
                            onForget: root.forgetSecret("password")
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
                                    onTextEdited: root.dirty = true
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
                                onTextEdited: root.dirty = true
                            }
                            SavedSecret {
                                shown: root.passphraseSaved
                                onForget: root.forgetSecret("passphrase")
                            }
                        }
                    }
                    Hint {
                        visible: root.auth === "interactive"
                        text: qsTr("Courier asks for the code at each upload. Automation can't type codes, so it can't upload to this server.")
                    }
                    Hint {
                        visible: root.supported && job.secretsAvailable === false
                        color: theme.warning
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
                        onToggled: root.dirty = true
                    }
                    FormSwitch {
                        objectName: "acceptFiles"
                        Layout.fillWidth: true
                        visible: root.canAccept
                        text: qsTr("Upload files other plugins send")
                        checked: root.acceptsFiles
                        onToggled: {
                            root.dirty = true
                            // Plugins are kept apart until the user allows it in MediaFlo's own question.
                            if (!checked || root.job.pluginsIsolated !== true || typeof root.host.askToConnectPlugins !== "function"
                                    || root.host.askToConnectPlugins())
                                root.host.setAcceptsFiles(checked)
                            checked = Qt.binding(() => root.acceptsFiles)
                        }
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
                            onActivated: root.dirty = true
                        }
                    }
                    Hint {
                        text: qsTr("Undo in MediaFlo changes only files on this computer; uploaded copies stay on the server.")
                    }
                }

                Card {
                    visible: root.canQueue
                    title: qsTr("Transfers")
                    description: qsTr("Uploads and downloads run in the background, so MediaFlo carries on meanwhile. Paused or interrupted files go on where they stopped, even after MediaFlo restarts.")
                    Labeled {
                        label: qsTr("Files at a time")
                        FormSelect {
                            id: simultaneousChoice
                            Accessible.name: qsTr("Files at a time")
                            model: [
                                { text: qsTr("One at a time"), value: 1 },
                                { text: qsTr("2 at a time"), value: 2 },
                                { text: qsTr("3 at a time"), value: 3 },
                                { text: qsTr("4 at a time"), value: 4 },
                                { text: qsTr("5 at a time"), value: 5 }
                            ]
                            onActivated: root.dirty = true
                        }
                    }
                    FormSwitch {
                        id: overwriteDownloadsSwitch
                        objectName: "overwriteDownloads"
                        Layout.fillWidth: true
                        text: qsTr("Replace files when downloading")
                        onToggled: root.dirty = true
                    }
                    Hint {
                        text: qsTr("Off keeps a file that is already on this computer.")
                    }
                    FormSwitch {
                        id: replaceSwitch
                        Layout.fillWidth: true
                        text: qsTr("Replace the original on the server")
                        onToggled: root.dirty = true
                    }
                    Hint {
                        text: qsTr("When a downloaded file is uploaded again, it takes the place of the original.")
                    }
                    FormSwitch {
                        id: removeDownloadedSwitch
                        Layout.fillWidth: true
                        text: qsTr("Then delete the copy on this computer")
                        onToggled: root.dirty = true
                    }
                    Hint {
                        text: qsTr("Downloads go to the folder Automation watches, so they are processed and uploaded again by themselves, or else to MediaFlo's default folder. Files from the upload folder keep their folders, so MediaFlo sees the same collection.")
                    }
                }

                Card {
                    visible: !!root.job.app && root.job.app.supported === true
                    title: qsTr("Open as an app")
                    description: qsTr("Add Courier to your app launcher to open it on its own, without the MediaFlo window. MediaFlo waits in the system tray meanwhile.")
                    FormSwitch {
                        id: appSwitch
                        Layout.fillWidth: true
                        text: qsTr("Courier in the app launcher")
                        checked: !!root.job.app && root.job.app.added === true
                        onToggled: {
                            const problem = root.host.setAppLauncher(checked)
                            appProblem.text = problem
                            checked = Qt.binding(() => !!root.job.app && root.job.app.added === true)
                        }
                    }
                    Hint {
                        id: appProblem
                        visible: text !== ""
                        color: theme.warning
                    }
                }
            }
        }

        // The server browser, where Courier opens.
        ColumnLayout {
            objectName: "courierBrowser"
            visible: root.browsing && !root.showTransfers
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 10
            Layout.leftMargin: 18
            Layout.rightMargin: 18
            Layout.bottomMargin: 14
            spacing: 10
            FitRow {
                id: browseBar
                Layout.fillWidth: true
                reserve: 120
                spacing: 8
                FormSelect {
                    objectName: "browseConnection"
                    visible: root.multipleConnections && root.connections.length > 1
                    Layout.preferredWidth: Math.min(180, browseBar.width / 3)
                    model: root.connections
                    textRole: "profileName"
                    valueRole: "profileId"
                    currentIndex: model.findIndex(entry => entry.profileId === root.connectionId)
                    Accessible.name: qsTr("Server to browse")
                    ToolTip.visible: hovered && root.dirty
                    ToolTip.text: qsTr("Save or discard your edits before browsing another connection.")
                    enabled: !root.dirty && !root.actionRunning
                    onActivated: root.switchBrowseConnection(model[currentIndex])
                }
                // With This computer beside it, the server side has its own Up and path, matching that side.
                ActionButton {
                    visible: !root.splitLocal
                    text: qsTr("Up")
                    iconName: "up"
                    roomy: browseBar.roomy
                    enabled: !!root.listing && root.listing.path !== "/" && !root.actionRunning
                    onClicked: root.browseTo(root.parentPath(root.listing.path))
                }
                Item {
                    visible: root.splitLocal
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                }
                Flickable {
                    id: crumbView
                    visible: !root.splitLocal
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
                                    color: theme.muted
                                    font.pixelSize: 13
                                }
                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: crumbText.implicitWidth + 12
                                    height: 26
                                    radius: 6 * theme.corner
                                    color: crumbMouse.containsMouse && !crumb.last ? theme.raised : "transparent"
                                    Text {
                                        id: crumbText
                                        anchors.centerIn: parent
                                        text: crumb.modelData.name
                                        color: crumb.last ? theme.text : theme.muted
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
                ActionButton {
                    objectName: "splitLocalButton"
                    visible: root.canSplit
                    text: qsTr("This computer")
                    iconName: root.splitLocal ? "collapse" : "expand"
                    roomy: browseBar.roomy
                    tip: root.splitLocal ? qsTr("Hide the files on this computer") : qsTr("Show the files on this computer beside the server's")
                    Accessible.description: root.splitLocal ? qsTr("Shown") : qsTr("Hidden")
                    onClicked: root.setSplitLocal(!root.splitLocal)
                }
                FormSwitch {
                    text: qsTr("Hidden items")
                    checked: root.browseHidden
                    enabled: !root.actionRunning
                    onToggled: {
                        root.browseHidden = checked
                        if (root.listing)
                            root.browseTo(root.listing.path)
                        if (root.splitLocal && root.localListing)
                            root.openLocal(root.localListing.path)
                    }
                }
                ActionButton {
                    objectName: "refreshButton"
                    text: qsTr("Refresh")
                    iconName: "refresh"
                    roomy: browseBar.roomy
                    tip: qsTr("Look at this folder again (F5)")
                    enabled: !root.actionRunning
                    onClicked: root.browseTo(root.listing ? root.listing.path : "")
                }
            }
            Item {
                id: browsePanes
                objectName: "courierBrowsePanes"
                Layout.fillWidth: true
                Layout.fillHeight: true
                property Item split: null
                // The server side's share, from the saved view until the divider is dragged.
                property real fraction: root.layoutView.fraction || 0.5
                Component.onCompleted: {
                    try {
                        split = Qt.createQmlObject("import MediaFlo.PluginControls 1.0; SplitPane { anchors.fill: parent; minimum: 260; stackWidth: 640; externalFraction: true; handleName: \"courierSplitHandle\" }", browsePanes)
                    } catch (error) {
                        split = null
                    }
                    if (!split)
                        return
                    split.fraction = Qt.binding(() => browsePanes.fraction)
                    split.showSecond = Qt.binding(() => root.splitLocal)
                    split.dragged.connect((position, total) => {
                        if (total <= 0)
                            return
                        browsePanes.fraction = Math.min(0.8, Math.max(0.2, position / total))
                        splitSave.restart()
                    })
                    split.first = serverPane
                    split.second = localPane
                }
                Timer {
                    id: splitSave
                    interval: 400
                    onTriggered: root.saveView({ fraction: browsePanes.fraction })
                }
                Rectangle {
                    id: serverPane
                    objectName: "courierServerPane"
                    // Placed by the SplitPane when MediaFlo has one; these are for older MediaFlo.
                    width: root.splitLocal ? Math.round((browsePanes.width - 10) / 2) : browsePanes.width
                    height: browsePanes.height
                    radius: 12 * theme.corner
                    color: theme.panel
                    border.color: root.paneHover && root.paneHover.side === "server" ? theme.accent : theme.border
                    border.width: root.paneHover && root.paneHover.side === "server" ? 2 : 1
                    clip: true
                    RowLayout {
                        id: serverHeader
                        objectName: "courierServerHeader"
                        visible: root.splitLocal
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.topMargin: 6
                        anchors.leftMargin: 10
                        anchors.rightMargin: 6
                        spacing: 6
                        ActionButton {
                            objectName: "serverUp"
                            iconName: "up"
                            tip: qsTr("Up one folder")
                            Accessible.name: qsTr("Up one folder")
                            enabled: !!root.listing && root.listing.path !== "/" && !root.actionRunning
                            onClicked: root.browseTo(root.parentPath(root.listing.path))
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text {
                                Layout.fillWidth: true
                                text: root.browseServerName
                                color: theme.text
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                            Text {
                                objectName: "serverPath"
                                Layout.fillWidth: true
                                text: root.listing ? root.listing.path : ""
                                color: theme.muted
                                font.pixelSize: 12
                                elide: Text.ElideLeft
                            }
                        }
                        ActionButton {
                            iconName: "folder"
                            tip: qsTr("Home folder")
                            Accessible.name: qsTr("Home folder")
                            enabled: !!root.listing && !!root.listing.home && root.listing.path !== root.listing.home && !root.actionRunning
                            onClicked: root.browseTo(root.listing.home)
                        }
                    }
                    ListView {
                        id: files
                        objectName: "courierFiles"
                        anchors.fill: parent
                        anchors.margins: 6
                        anchors.topMargin: serverHeader.visible ? serverHeader.height + 12 : 6
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        model: root.entries
                        ScrollBar.vertical: MediaScrollBar {}
                        opacity: root.browseRunning ? 0.5 : 1
                        currentIndex: -1
                        keyNavigationEnabled: true
                        Keys.onMenuPressed: root.openBrowseMenu(currentItem ? currentItem.modelData : null)
                        Keys.onSpacePressed: currentItem && root.canDownload ? root.togglePick(currentItem.modelData.name) : undefined
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_F10 && (event.modifiers & Qt.ShiftModifier)) {
                                root.openBrowseMenu(currentItem ? currentItem.modelData : null)
                                event.accepted = true
                            }
                        }
                        delegate: Rectangle {
                            id: row
                            required property var modelData
                            required property int index
                            border.width: ListView.isCurrentItem && files.activeFocus ? 1 : 0
                            border.color: theme.accent
                            width: ListView.view.width - (files.contentHeight > files.height ? 22 : 0)
                            height: 34
                            radius: 7 * theme.corner
                            color: root.paneHover && root.paneHover.side === "server" && root.paneHover.index === index ? root.dropRowColor
                                   : root.picked[root.childPath(modelData.name)] ? theme.selected
                                   : rowMouse.containsMouse ? theme.raised : "transparent"
                            Accessible.role: Accessible.ListItem
                            Accessible.name: modelData.name
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 12
                                spacing: 10
                                RowCheck {
                                    objectName: "pick_" + row.modelData.name
                                    visible: root.canDownload
                                    checked: !!root.picked[root.childPath(row.modelData.name)]
                                    enabled: !root.actionRunning
                                    Accessible.name: qsTr("Select %1").arg(row.modelData.name)
                                    onClicked: root.togglePick(row.modelData.name)
                                }
                                Glyph {
                                    iconName: row.modelData.folder ? "folder" : "file"
                                    ink: row.modelData.folder ? theme.remote : theme.muted
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: row.modelData.name
                                    color: theme.text
                                    font.pixelSize: 13
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    visible: !row.modelData.folder
                                    text: root.humanSize(row.modelData.size)
                                    color: theme.muted
                                    font.pixelSize: 12
                                }
                                Text {
                                    visible: root.wide && row.modelData.modified > 0
                                    Layout.preferredWidth: 130
                                    horizontalAlignment: Text.AlignRight
                                    text: new Date(row.modelData.modified * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat)
                                    color: theme.muted
                                    font.pixelSize: 12
                                }
                            }
                            // Click a folder to open it; double-click a file to download it; right-click either for more.
                            MouseArea {
                                id: rowMouse
                                anchors.fill: parent
                                anchors.leftMargin: root.canDownload ? 34 : 0
                                hoverEnabled: true
                                enabled: !root.actionRunning
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: dragged ? Qt.ClosedHandCursor : row.modelData.folder ? Qt.PointingHandCursor : Qt.ArrowCursor
                                // Keeps the list from scrolling instead while a row is dragged to This computer.
                                preventStealing: root.splitLocal
                                property point pressAt
                                property bool dragged: false
                                onPressed: mouse => { pressAt = Qt.point(mouse.x, mouse.y); dragged = false }
                                onPositionChanged: mouse => { if (root.trackPaneDrag("server", row.modelData, rowMouse, mouse)) dragged = true }
                                onReleased: if (dragged) root.finishPaneDrag()
                                onCanceled: { root.paneDrag = null; root.paneHover = null; dragged = false }
                                onClicked: mouse => {
                                    if (dragged)
                                        return
                                    files.currentIndex = row.index
                                    files.forceActiveFocus()
                                    if (mouse.button === Qt.RightButton)
                                        root.openBrowseMenu(row.modelData)
                                    else if (row.modelData.folder)
                                        root.browseTo(root.childPath(row.modelData.name))
                                }
                                onDoubleClicked: mouse => {
                                    if (mouse.button !== Qt.LeftButton || row.modelData.folder || !root.canDownload)
                                        return
                                    root.pickOnly(row.modelData.name)
                                    root.measurePicked()
                                }
                            }
                        }
                    }
                    ZeroState {
                        id: folderEmpty
                        objectName: "courierFolderEmpty"
                        readonly property bool reading: root.browseRunning && root.entries.length === 0
                        visible: reading || (!root.browseRunning && (!root.canBrowse || root.browseError !== "" || (!!root.listing && root.entries.length === 0)))
                        busy: reading
                        iconName: !root.canBrowse ? "settings" : root.browseError !== "" ? "warning" : "folder"
                        title: reading ? qsTr("Reading the folder\u2026")
                               : !root.canBrowse ? qsTr("No server yet") : root.browseError !== "" ? qsTr("Couldn't open this folder") : qsTr("This folder is empty")
                        hint: reading ? ""
                              : !root.canBrowse ? qsTr("Add your server and user name in Settings, then save.")
                              : root.browseError !== "" ? root.browseError : root.canDropUpload ? qsTr("Drop files here to upload them to this folder.") : ""
                        actionText: reading ? "" : !root.canBrowse ? qsTr("Open settings") : root.browseError !== "" ? qsTr("Try again") : ""
                        actionIcon: !root.canBrowse ? "settings" : "refresh"
                        onActivated: !root.canBrowse ? root.showSettings = true : root.browseTo(root.listing ? root.listing.path : "")
                    }
                }
                // This computer: upload what is picked here to the server folder, or download what is picked there here.
                Rectangle {
                    id: localPane
                    objectName: "courierLocalPane"
                    visible: root.splitLocal
                    x: serverPane.width + 10
                    width: Math.max(0, browsePanes.width - x)
                    height: browsePanes.height
                    radius: 12 * theme.corner
                    color: theme.panel
                    border.color: root.paneHover && root.paneHover.side === "local" ? theme.accent : theme.border
                    border.width: root.paneHover && root.paneHover.side === "local" ? 2 : 1
                    clip: true
                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 6
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.leftMargin: 4
                            spacing: 6
                            ActionButton {
                                objectName: "localUp"
                                iconName: "up"
                                tip: qsTr("Up one folder")
                                Accessible.name: qsTr("Up one folder")
                                enabled: !!root.localListing && root.localListing.parent !== ""
                                onClicked: root.openLocal(root.localListing.parent)
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                Text {
                                    text: qsTr("This computer")
                                    color: theme.text
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    objectName: "localPath"
                                    Layout.fillWidth: true
                                    text: root.localListing ? root.localListing.path : ""
                                    color: theme.muted
                                    font.pixelSize: 12
                                    elide: Text.ElideLeft
                                }
                            }
                            ActionButton {
                                iconName: "folder"
                                tip: qsTr("Home folder")
                                Accessible.name: qsTr("Home folder")
                                enabled: !!root.localListing && root.localListing.path !== root.localListing.home
                                onClicked: root.openLocal(root.localListing.home)
                            }
                        }
                        ListView {
                            id: localFiles
                            objectName: "courierLocalFiles"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: root.localEntries
                            ScrollBar.vertical: MediaScrollBar {}
                            currentIndex: -1
                            keyNavigationEnabled: true
                            Keys.onSpacePressed: currentItem ? root.toggleLocalPick(currentItem.modelData.path) : undefined
                            Keys.onReturnPressed: currentItem && currentItem.modelData.folder ? root.openLocal(currentItem.modelData.path) : undefined
                            Keys.onBackPressed: root.localListing && root.localListing.parent !== "" ? root.openLocal(root.localListing.parent) : undefined
                            delegate: Rectangle {
                                id: localRow
                                required property var modelData
                                required property int index
                                border.width: ListView.isCurrentItem && localFiles.activeFocus ? 1 : 0
                                border.color: theme.accent
                                width: ListView.view.width - (localFiles.contentHeight > localFiles.height ? 22 : 0)
                                height: 34
                                radius: 7 * theme.corner
                                color: root.paneHover && root.paneHover.side === "local" && root.paneHover.index === index ? root.dropRowColor
                                       : root.localPicked[modelData.path] ? theme.selected
                                       : localMouse.containsMouse ? theme.raised : "transparent"
                                Accessible.role: Accessible.ListItem
                                Accessible.name: modelData.name
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 12
                                    spacing: 10
                                    RowCheck {
                                        objectName: "localPick_" + localRow.modelData.name
                                        checked: !!root.localPicked[localRow.modelData.path]
                                        Accessible.name: qsTr("Select %1").arg(localRow.modelData.name)
                                        onClicked: root.toggleLocalPick(localRow.modelData.path)
                                    }
                                    Glyph {
                                        iconName: localRow.modelData.folder ? "folder" : "file"
                                        ink: localRow.modelData.folder ? theme.accent : theme.muted
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: localRow.modelData.name
                                        color: theme.text
                                        font.pixelSize: 13
                                        elide: Text.ElideMiddle
                                    }
                                    Text {
                                        visible: !localRow.modelData.folder
                                        text: root.humanSize(localRow.modelData.size)
                                        color: theme.muted
                                        font.pixelSize: 12
                                    }
                                }
                                // Click a folder to open it, or a file to pick it.
                                MouseArea {
                                    id: localMouse
                                    anchors.fill: parent
                                    anchors.leftMargin: 34
                                    hoverEnabled: true
                                    cursorShape: dragged ? Qt.ClosedHandCursor : localRow.modelData.folder ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    preventStealing: true
                                    property point pressAt
                                    property bool dragged: false
                                    onPressed: mouse => { pressAt = Qt.point(mouse.x, mouse.y); dragged = false }
                                    onPositionChanged: mouse => { if (root.trackPaneDrag("local", localRow.modelData, localMouse, mouse)) dragged = true }
                                    onReleased: if (dragged) root.finishPaneDrag()
                                    onCanceled: { root.paneDrag = null; root.paneHover = null; dragged = false }
                                    onClicked: {
                                        if (dragged)
                                            return
                                        localFiles.currentIndex = localRow.index
                                        localFiles.forceActiveFocus()
                                        if (localRow.modelData.folder)
                                            root.openLocal(localRow.modelData.path)
                                        else
                                            root.toggleLocalPick(localRow.modelData.path)
                                    }
                                }
                            }
                            ZeroState {
                                objectName: "courierLocalEmpty"
                                anchors.fill: parent
                                visible: !!root.localListing && (root.localListing.error !== "" || root.localEntries.length === 0)
                                iconName: root.localListing && root.localListing.error !== "" ? "warning" : "folder"
                                title: root.localListing && root.localListing.error !== "" ? qsTr("Couldn't open this folder") : qsTr("This folder is empty")
                                hint: root.localListing ? root.localListing.error : ""
                            }
                        }
                        Flow {
                            Layout.fillWidth: true
                            Layout.leftMargin: 4
                            Layout.bottomMargin: 2
                            spacing: 8
                            ActionButton {
                                objectName: "uploadPicked"
                                text: root.localPickedCount > 1 ? qsTr("Upload %n items", "", root.localPickedCount) : qsTr("Upload")
                                iconName: "export"
                                tip: root.listing ? qsTr("Upload what is selected here to %1").arg(root.listing.path) : ""
                                enabled: root.localPickedCount > 0 && !!root.listing && root.canDropUpload
                                onClicked: root.uploadLocalPicked()
                            }
                            ActionButton {
                                objectName: "downloadHere"
                                visible: root.canDownload
                                text: root.pickedCount > 1 ? qsTr("Download %n items here", "", root.pickedCount) : qsTr("Download here")
                                iconName: "import"
                                tip: root.localListing ? qsTr("Download what is selected on the server to %1").arg(root.localListing.path) : ""
                                enabled: root.pickedCount > 0 && !!root.localListing && root.localListing.error === "" && !root.actionRunning
                                onClicked: root.downloadHere()
                            }
                        }
                    }
                }
            }
            Hint {
                visible: !!root.listing && root.listing.more > 0
                text: qsTr("Showing the first %1 items; %2 more are not listed.").arg(root.entries.length).arg(root.listing ? root.listing.more : 0)
            }
            Rectangle {
                id: summaryCard
                objectName: "downloadSummary"
                readonly property var info: root.downloadSummary
                readonly property bool tight: !!info && info.free >= 0 && info.free < info.bytes
                readonly property int failed: info ? Object.keys(info.errors || {}).length : 0
                visible: !!info
                Layout.fillWidth: true
                implicitHeight: summaryColumn.implicitHeight + 24
                radius: 12 * theme.corner
                color: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.08)
                border.color: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.35)
                ColumnLayout {
                    id: summaryColumn
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        Glyph {
                            iconName: "import"
                            ink: theme.accent
                            Layout.alignment: Qt.AlignTop
                            Layout.topMargin: 2
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 3
                            Text {
                                objectName: "downloadSummaryTotal"
                                Layout.fillWidth: true
                                text: !summaryCard.info ? ""
                                      : summaryCard.info.files === 0 ? qsTr("Nothing to download") : qsTr("Ready to download")
                                color: theme.text
                                font.pixelSize: 15
                                font.weight: Font.DemiBold
                            }
                            Hint {
                                text: !summaryCard.info ? ""
                                      : summaryCard.info.files === 0 ? qsTr("The folders picked are empty.")
                                      : summaryCard.info.picked === 1 && summaryCard.info.files === 1 ? ""
                                      : summaryCard.info.picked === 1 ? qsTr("Everything in the selected folder")
                                      : qsTr("From %1 selected items, folders included").arg(summaryCard.info.picked)
                                visible: text !== ""
                            }
                        }
                        ActionButton {
                            Layout.alignment: Qt.AlignVCenter
                            text: qsTr("Cancel")
                            iconName: "remove"
                            onClicked: root.downloadSummary = null
                        }
                        ActionButton {
                            objectName: "confirmDownload"
                            Layout.alignment: Qt.AlignVCenter
                            text: qsTr("Download")
                            iconName: "import"
                            primary: true
                            enabled: !!summaryCard.info && summaryCard.info.files > 0 && !root.actionRunning
                            onClicked: root.downloadPicked()
                        }
                    }
                    FactGrid {
                        objectName: "downloadFacts"
                        visible: !!summaryCard.info && summaryCard.info.files > 0
                        facts: !summaryCard.info ? [] : [
                            { key: "files", label: qsTr("Files"), value: summaryCard.info.files.toLocaleString(Qt.locale(), "f", 0) },
                            { key: "size", label: qsTr("Size"), value: root.humanSize(summaryCard.info.bytes) },
                            { key: "folder", label: qsTr("Destination"), value: summaryCard.info.folder, tip: summaryCard.info.folder },
                            { key: "free", label: qsTr("Free space"), value: summaryCard.info.free >= 0 ? root.humanSize(summaryCard.info.free) : "",
                              badge: summaryCard.tight ? qsTr("Not enough") : "", badgeLevel: "warning",
                              tip: summaryCard.tight ? qsTr("There isn't enough free space for all of it.") : "" }
                        ]
                    }
                    Hint {
                        visible: summaryCard.tight || summaryCard.failed > 0
                        color: theme.warning
                        text: (summaryCard.tight ? qsTr("There isn't enough free space for all of it.") : "")
                              + (summaryCard.tight && summaryCard.failed > 0 ? " " : "")
                              + (summaryCard.failed > 0 ? (summaryCard.failed === 1 ? qsTr("1 item could not be opened and is left out.") : qsTr("%1 items could not be opened and are left out.").arg(summaryCard.failed)) : "")
                    }
                }
            }
        }

        // The transfer queue, in place of the browser while open.
        ColumnLayout {
            objectName: "courierTransfers"
            visible: root.showTransfers
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 10
            Layout.leftMargin: 18
            Layout.rightMargin: 18
            Layout.bottomMargin: 14
            spacing: 10
            FitRow {
                id: transfersBar
                Layout.fillWidth: true
                reserve: 140
                spacing: 8
                Text {
                    Layout.fillWidth: true
                    text: root.showHistory ? (root.transferHistory.length === 1 ? qsTr("1 transfer in the history") : qsTr("%1 transfers in the history").arg(root.transferHistory.length))
                          : root.transferState.items.length === 0 ? qsTr("Nothing to send or fetch.")
                          : [qsTr("%n sending", "", root.transferCounts.running || 0),
                             qsTr("%n waiting", "", root.transferCounts.queued || 0),
                             (root.transferCounts.paused || 0) > 0 ? qsTr("%n paused", "", root.transferCounts.paused) : "",
                             (root.transferCounts.failed || 0) > 0 ? qsTr("%n failed", "", root.transferCounts.failed) : "",
                             root.transferState.speed].filter(part => part !== "").join(" · ")
                    color: theme.muted
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
                ActionButton {
                    objectName: "transferHistoryButton"
                    visible: historyPanel.available
                    text: root.showHistory ? qsTr("Queue") : qsTr("History")
                    iconName: root.showHistory ? "import" : "history"
                    roomy: transfersBar.roomy
                    tip: root.showHistory ? qsTr("Show the transfers in the queue") : qsTr("Show transfers that have finished, failed or been cancelled")
                    onClicked: root.showHistory = !root.showHistory
                }
                ActionButton {
                    visible: !root.showHistory
                    text: qsTr("Pause all")
                    iconName: "pause"
                    roomy: transfersBar.roomy
                    enabled: root.activeTransfers > 0
                    onClicked: root.control("pause")
                }
                ActionButton {
                    visible: !root.showHistory
                    text: qsTr("Resume all")
                    iconName: "play"
                    roomy: transfersBar.roomy
                    enabled: (root.transferCounts.paused || 0) + (root.transferCounts.failed || 0) > 0
                    onClicked: root.control("resume")
                }
                ActionButton {
                    visible: !root.showHistory
                    text: qsTr("Cancel all")
                    iconName: "stop"
                    roomy: transfersBar.roomy
                    danger: true
                    enabled: root.unfinishedTransfers > 0
                    onClicked: root.control("cancel")
                }
            }
            Rectangle {
                objectName: "courierSignIn"
                visible: root.transferState.signIn !== ""
                Layout.fillWidth: true
                implicitHeight: signInRow.implicitHeight + 20
                radius: 10 * theme.corner
                color: Qt.rgba(theme.warning.r, theme.warning.g, theme.warning.b, 0.12)
                border.color: Qt.rgba(theme.warning.r, theme.warning.g, theme.warning.b, 0.5)
                RowLayout {
                    id: signInRow
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 10
                    Glyph { iconName: "warning"; ink: theme.warning }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Courier could not sign in on its own: %1").arg(root.transferState.signIn)
                        color: theme.text
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                    }
                    ActionButton {
                        text: qsTr("Sign in")
                        primary: true
                        enabled: !root.actionRunning
                        onClicked: root.runAction("signin", qsTr("Signing in to %1").arg(hostField.text.trim()))
                    }
                }
            }
            Rectangle {
                id: historyPanel
                objectName: "courierHistory"
                // HistoryList arrived in MediaFlo 1.14.5. Made here rather than declared, so older versions still load Courier.
                readonly property bool available: list !== null
                property var list: null
                visible: root.showHistory && available
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 12 * theme.corner
                color: theme.panel
                border.color: theme.border
                clip: true
                Component.onCompleted: {
                    try {
                        list = Qt.createQmlObject('import MediaFlo.PluginControls 1.0\nHistoryList { objectName: "courierHistoryList"; anchors.fill: parent; anchors.margins: 6; timeRole: "time" }',
                                                  historyPanel, "CourierHistory")
                    } catch (error) {
                        list = null
                        return
                    }
                    list.delegate = historyRow
                    list.entries = Qt.binding(() => root.transferHistory)
                    list.emptyTitle = qsTr("No finished transfers yet")
                    list.emptyHint = qsTr("Uploads and downloads show here once they finish, fail or are cancelled.")
                }
                Component {
                    id: historyRow
                    Rectangle {
                        id: row
                        property var entry: ({})
                        property int entryIndex: -1
                        implicitHeight: Math.max(50, historyBody.implicitHeight + 14)
                        radius: 7 * theme.corner
                        color: rowMouse.containsMouse ? theme.raised : "transparent"
                        Accessible.role: Accessible.ListItem
                        Accessible.name: (entry.name || "") + ", " + root.stateText(entry.state)
                        MouseArea { id: rowMouse; anchors.fill: parent; hoverEnabled: true }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 10
                            Glyph {
                                iconName: row.entry.kind === "upload" ? "export" : "import"
                                ink: row.entry.kind === "upload" ? theme.remote : theme.accent
                            }
                            ColumnLayout {
                                id: historyBody
                                Layout.fillWidth: true
                                spacing: 3
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text {
                                        Layout.fillWidth: true
                                        text: row.entry.name || ""
                                        color: theme.text
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                        elide: Text.ElideMiddle
                                    }
                                    StatusPill {
                                        Layout.preferredHeight: 20
                                        label: root.stateText(row.entry.state)
                                        level: root.stateLevel(row.entry.state)
                                    }
                                    Text {
                                        text: historyPanel.list ? historyPanel.list.timeText(row.entry) : ""
                                        color: theme.muted
                                        font.pixelSize: 12
                                    }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: row.entry.state === "failed" ? row.entry.error
                                          : [row.entry.kind === "upload" ? row.entry.remote : row.entry.local,
                                             row.entry.size > 0 ? root.humanSize(row.entry.size) : ""].filter(part => !!part).join(" · ")
                                    color: row.entry.state === "failed" ? theme.bad : theme.muted
                                    font.pixelSize: 12
                                    elide: Text.ElideMiddle
                                }
                            }
                        }
                    }
                }
            }
            Rectangle {
                visible: !root.showHistory || !historyPanel.available
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 12 * theme.corner
                color: theme.panel
                border.color: theme.border
                clip: true
                ListView {
                    id: transferList
                    objectName: "courierTransferList"
                    anchors.fill: parent
                    anchors.margins: 6
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.transferState.items
                    ScrollBar.vertical: MediaScrollBar {}
                    currentIndex: -1
                    keyNavigationEnabled: true
                    activeFocusOnTab: true
                    readonly property var current: currentIndex >= 0 && currentIndex < root.transferState.items.length ? root.transferState.items[currentIndex] : null
                    // Status updates replace the list, so the selected transfer is kept by its id.
                    property var currentId: null
                    function select(index) {
                        const items = root.transferState.items
                        if (index < 0 || index >= items.length)
                            return
                        currentIndex = index
                        currentId = items[index].id
                    }
                    onModelChanged: Qt.callLater(() => {
                        currentIndex = currentId === null ? -1 : root.transferState.items.findIndex(item => item.id === currentId)
                    })
                    Keys.onUpPressed: select(Math.max(0, currentIndex - 1))
                    Keys.onDownPressed: select(Math.min(count - 1, currentIndex + 1))
                    Keys.onSpacePressed: {
                        if (current && ["queued", "running"].includes(current.state))
                            root.control("pause", [current.id])
                        else if (current && ["paused", "failed"].includes(current.state))
                            root.control("resume", [current.id])
                    }
                    Keys.onDeletePressed: {
                        if (current && ["queued", "running", "paused", "failed"].includes(current.state))
                            root.control("cancel", [current.id])
                    }
                    Keys.onMenuPressed: current ? root.openTransferMenu(current) : undefined
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_F10 && (event.modifiers & Qt.ShiftModifier) && current) {
                            root.openTransferMenu(current)
                            event.accepted = true
                        }
                    }
                    delegate: Rectangle {
                        id: transfer
                        required property var modelData
                        required property int index
                        readonly property bool stoppable: ["queued", "running"].includes(modelData.state)
                        readonly property bool resumable: ["paused", "failed"].includes(modelData.state)
                        readonly property bool open: stoppable || resumable
                        width: ListView.view.width - (transferList.contentHeight > transferList.height ? 22 : 0)
                        height: Math.max(58, transferBody.implicitHeight + 16)
                        radius: 7 * theme.corner
                        color: ListView.isCurrentItem && transferList.activeFocus ? theme.selected
                               : transferMouse.containsMouse ? theme.raised : "transparent"
                        Accessible.role: Accessible.ListItem
                        Accessible.name: modelData.name + ", " + root.stateText(modelData.state)
                        MouseArea {
                            id: transferMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            onClicked: mouse => {
                                transferList.select(transfer.index)
                                transferList.forceActiveFocus()
                                if (mouse.button === Qt.RightButton)
                                    root.openTransferMenu(transfer.modelData)
                            }
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 8
                            spacing: 10
                            Glyph {
                                iconName: transfer.modelData.kind === "upload" ? "export" : "import"
                                ink: transfer.modelData.kind === "upload" ? theme.remote : theme.accent
                                ToolTip.visible: kindMouse.containsMouse
                                ToolTip.text: transfer.modelData.kind === "upload" ? qsTr("Upload") : qsTr("Download")
                                MouseArea { id: kindMouse; anchors.fill: parent; hoverEnabled: true }
                            }
                            ColumnLayout {
                                id: transferBody
                                Layout.fillWidth: true
                                spacing: 4
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Text {
                                        Layout.fillWidth: true
                                        text: transfer.modelData.name
                                        color: theme.text
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                        elide: Text.ElideMiddle
                                    }
                                    WorkPill {
                                        Layout.preferredHeight: 20
                                        working: transfer.modelData.state === "running"
                                        label: root.stateText(transfer.modelData.state)
                                        level: root.stateLevel(transfer.modelData.state)
                                    }
                                }
                                MediaProgressBar {
                                    Layout.fillWidth: true
                                    visible: transfer.open
                                    value: transfer.modelData.size > 0 ? transfer.modelData.done / transfer.modelData.size : 0
                                    Accessible.name: qsTr("Progress of %1").arg(transfer.modelData.name)
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: root.transferText(transfer.modelData) || (transfer.modelData.kind === "upload" ? transfer.modelData.remote : transfer.modelData.local)
                                    color: transfer.modelData.state === "failed" ? theme.bad : theme.muted
                                    font.pixelSize: 12
                                    wrapMode: transfer.modelData.state === "failed" ? Text.WordWrap : Text.NoWrap
                                    maximumLineCount: 2
                                    elide: transfer.modelData.state === "failed" ? Text.ElideRight : Text.ElideMiddle
                                    ToolTip.visible: detailMouse.containsMouse && truncated
                                    ToolTip.text: text
                                    MouseArea { id: detailMouse; anchors.fill: parent; hoverEnabled: true }
                                }
                            }
                            ActionButton {
                                visible: transfer.open
                                implicitWidth: 32
                                leftPadding: 0
                                rightPadding: 0
                                iconName: transfer.stoppable ? "pause" : "play"
                                Accessible.name: transfer.stoppable ? qsTr("Pause") : qsTr("Resume")
                                tip: Accessible.name
                                onClicked: root.control(transfer.stoppable ? "pause" : "resume", [transfer.modelData.id])
                            }
                            ActionButton {
                                visible: transfer.open
                                implicitWidth: 32
                                leftPadding: 0
                                rightPadding: 0
                                iconName: "remove"
                                danger: true
                                Accessible.name: qsTr("Cancel")
                                tip: Accessible.name
                                onClicked: root.control("cancel", [transfer.modelData.id])
                            }
                        }
                    }
                }
                ZeroState {
                    id: transfersEmpty
                    objectName: "courierTransfersEmpty"
                    visible: root.transferState.items.length === 0
                    iconName: "import"
                    title: qsTr("No transfers")
                    hint: root.canDownload ? qsTr("Files MediaFlo uploads, and files you download from the server to process again, show here.")
                                           : qsTr("Files MediaFlo uploads show here.")
                    actionText: qsTr("Browse the server")
                    actionIcon: "folder"
                    onActivated: {
                        root.transfersPage = false
                        root.browseIfIdle()
                    }
                }
            }
        }

        // The footer bar: what Courier is doing or did last on the left, the page's actions on the right.
        Rectangle {
            id: footerBar
            Layout.fillWidth: true
            implicitHeight: footerRow.implicitHeight + 20
            color: theme.panel
            Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: theme.border }
            FitRow {
                id: footerRow
                anchors { fill: parent; margins: 10; leftMargin: 16; rightMargin: 16 }
                reserve: 160
                spacing: 8
                WorkPill {
                    objectName: "courierStatusPill"
                    visible: status.result || root.actionRunning
                    Layout.preferredHeight: 22
                    working: root.actionRunning
                    level: root.actionRunning ? "info" : root.action.ok ? "good" : "bad"
                    label: root.actionRunning ? qsTr("Working") : root.action.ok ? qsTr("Done") : qsTr("Failed")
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
                          : root.showTransfers ? root.notice
                          : root.browsing ? place
                          : root.dirty ? qsTr("Save to keep your changes.")
                          : result ? root.action.text : root.notice
                    color: theme.muted
                    font.pixelSize: 12
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                Text {
                    objectName: "courierPercent"
                    visible: root.actionRunning && root.actionProgress >= 0
                    text: qsTr("%1 %").arg(Math.round(root.actionProgress * 100))
                    color: theme.muted
                    font.pixelSize: 12
                    font.features: { "tnum": 1 }
                }
                ActionButton {
                    objectName: "cancelActionButton"
                    visible: root.actionRunning && (root.showSettings || root.browseRunning)
                    text: qsTr("Cancel")
                    iconName: "stop"
                    roomy: footerRow.roomy
                    onClicked: root.host.cancelUploadAction()
                }
                ActionButton {
                    visible: root.browsing && !root.showTransfers && root.canDownload && root.entries.length > 0
                    text: root.pickedCount > 0 ? qsTr("Clear") : qsTr("Select all")
                    iconName: root.pickedCount > 0 ? "clear" : "check"
                    roomy: footerRow.roomy
                    enabled: !root.actionRunning
                    onClicked: root.pickedCount > 0 ? root.picked = ({}) : root.pickAll()
                }
                ActionButton {
                    objectName: "downloadButton"
                    visible: root.browsing && !root.showTransfers && root.canDownload
                    text: root.pickedCount > 0 ? qsTr("Download (%1)").arg(root.pickedCount) : qsTr("Download")
                    iconName: "import"
                    roomy: footerRow.roomy
                    tip: qsTr("Download the selected files and folders to process them again in MediaFlo")
                    enabled: root.pickedCount > 0 && !root.actionRunning && !root.downloadSummary
                    onClicked: root.measurePicked()
                }
                ActionButton {
                    objectName: "clearHistoryButton"
                    visible: root.showTransfers && root.showHistory && historyPanel.available
                    text: qsTr("Clear history")
                    iconName: "trash"
                    roomy: footerRow.roomy
                    enabled: root.transferHistory.length > 0
                    onClicked: root.control("clearHistory")
                }
                ActionButton {
                    visible: root.showTransfers && !(root.showHistory && historyPanel.available)
                    text: qsTr("Clear finished")
                    iconName: "trash"
                    roomy: footerRow.roomy
                    enabled: root.finishedTransfers > 0
                    onClicked: root.control("clear")
                }
                ActionButton {
                    objectName: "useFolderButton"
                    visible: root.browsing && !root.showTransfers
                    text: qsTr("Upload here")
                    iconName: "check"
                    roomy: footerRow.roomy
                    primary: true
                    tip: root.listing ? qsTr("Send uploads to %1").arg(root.listing.path) : ""
                    enabled: !!root.listing && !root.actionRunning && root.listing.path !== root.listing.root
                    onClicked: root.useFolder()
                }
                ActionButton {
                    visible: root.showSettings
                    text: qsTr("Test connection")
                    iconName: "bolt"
                    roomy: footerRow.roomy
                    enabled: root.supported && !root.actionRunning
                    onClicked: root.runAction("test", qsTr("Testing the connection to %1").arg(hostField.text.trim()))
                }
                ActionButton {
                    objectName: "saveButton"
                    visible: root.showSettings
                    text: qsTr("Save")
                    iconName: "check"
                    roomy: footerRow.roomy
                    primary: true
                    enabled: root.supported && !root.actionRunning
                    onClicked: root.save()
                }
            }
        }
    }

    // Right-click a file or folder on the server, or press the Menu key, for what Courier can do with it.
    Menu {
        id: browseMenu
        objectName: "browseMenu"
        property var entry: null
        readonly property string path: entry ? root.childPath(entry.name) : ""
        readonly property int pickCount: root.pickedCount

        MenuItem {
            objectName: "browseMenuOpen"
            text: qsTr("Open")
            iconName: "folder"
            visible: !!browseMenu.entry && browseMenu.entry.folder
            height: visible ? implicitHeight : 0
            onTriggered: root.browseTo(browseMenu.path)
        }
        MenuItem {
            objectName: "browseMenuDownload"
            text: browseMenu.pickCount > 1 ? qsTr("Download %n items", "", browseMenu.pickCount) : qsTr("Download")
            iconName: "import"
            shortcutText: qsTr("Ctrl+D")
            tip: qsTr("Download to %1 to process again in MediaFlo").arg(root.knownDownloadFolder() || qsTr("MediaFlo's default folder"))
            visible: root.canDownload
            height: visible ? implicitHeight : 0
            enabled: browseMenu.pickCount > 0 && !root.actionRunning
            onTriggered: root.measurePicked()
        }
        MenuItem {
            objectName: "browseMenuDownloadTo"
            text: qsTr("Download to…")
            tip: qsTr("Choose a folder on this computer for these downloads only.")
            visible: root.canDownload && typeof root.host.chooseFolder === "function"
            height: visible ? implicitHeight : 0
            enabled: browseMenu.pickCount > 0 && !root.actionRunning
            onTriggered: root.downloadTo()
        }
        MenuItem {
            objectName: "browseMenuDownloadHere"
            text: qsTr("Download to This computer")
            tip: root.localListing ? qsTr("Download to %1, the folder open beside the server").arg(root.localListing.path) : ""
            visible: root.canDownload && root.splitLocal && !!root.localListing
            height: visible ? implicitHeight : 0
            enabled: browseMenu.pickCount > 0 && !root.actionRunning
            onTriggered: root.downloadHere()
        }
        MenuSeparator { visible: root.canDownload }
        MenuItem {
            text: browseMenu.entry && root.picked[browseMenu.path] ? qsTr("Deselect") : qsTr("Select")
            visible: root.canDownload && !!browseMenu.entry
            height: visible ? implicitHeight : 0
            onTriggered: root.togglePick(browseMenu.entry.name)
        }
        MenuItem {
            text: qsTr("Select all")
            shortcutText: qsTr("Ctrl+A")
            visible: root.canDownload
            height: visible ? implicitHeight : 0
            onTriggered: root.pickAll()
        }
        MenuSeparator {}
        MenuItem {
            objectName: "browseMenuUploadHere"
            text: browseMenu.entry && browseMenu.entry.folder ? qsTr("Send uploads to this folder") : qsTr("Send uploads here")
            iconName: "export"
            readonly property string target: browseMenu.entry && browseMenu.entry.folder ? browseMenu.path : (root.listing ? root.listing.path : "")
            tip: qsTr("Upload MediaFlo's files to %1 from now on.").arg(target)
            enabled: target !== "" && target !== folderField.text.trim() && !root.actionRunning
            onTriggered: root.uploadTo(target)
        }
        MenuItem {
            text: qsTr("Refresh")
            shortcutText: "F5"
            enabled: !root.actionRunning
            onTriggered: root.browseTo(root.listing ? root.listing.path : "")
        }
    }

    // Right-click a transfer, or press the Menu key on the one selected, to pause, retry, or find its files.
    Menu {
        id: transferMenu
        objectName: "transferMenu"
        property var transfer: null
        readonly property bool stoppable: !!transfer && ["queued", "running"].includes(transfer.state)
        readonly property bool resumable: !!transfer && ["paused", "failed"].includes(transfer.state)

        MenuItem {
            objectName: "transferMenuPause"
            text: transferMenu.stoppable ? qsTr("Pause") : transferMenu.transfer && transferMenu.transfer.state === "failed" ? qsTr("Retry") : qsTr("Resume")
            iconName: transferMenu.stoppable ? "pause" : "play"
            shortcutText: qsTr("Space")
            enabled: transferMenu.stoppable || transferMenu.resumable
            onTriggered: root.control(transferMenu.stoppable ? "pause" : "resume", [transferMenu.transfer.id])
        }
        MenuItem {
            objectName: "transferMenuCancel"
            text: qsTr("Cancel")
            iconName: "remove"
            shortcutText: qsTr("Del")
            enabled: transferMenu.stoppable || transferMenu.resumable
            onTriggered: root.control("cancel", [transferMenu.transfer.id])
        }
        MenuSeparator {}
        MenuItem {
            objectName: "transferMenuShowLocal"
            text: qsTr("Show in folder")
            iconName: "folder"
            tip: transferMenu.transfer ? transferMenu.transfer.local : ""
            enabled: !!transferMenu.transfer && transferMenu.transfer.local !== ""
            onTriggered: Qt.openUrlExternally(root.fileUrl(root.localParent(transferMenu.transfer.local)))
        }
        MenuItem {
            objectName: "transferMenuShowRemote"
            text: qsTr("Show on server")
            iconName: "server"
            tip: transferMenu.transfer ? root.parentPath(transferMenu.transfer.remote) : ""
            enabled: !!transferMenu.transfer && root.canBrowse && !root.actionRunning
            onTriggered: root.browseTo(root.parentPath(transferMenu.transfer.remote))
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Clear finished")
            iconName: "trash"
            enabled: root.finishedTransfers > 0
            onTriggered: root.control("clear")
        }
    }

    // Follows the pointer while a row is dragged between the two sides.
    Rectangle {
        objectName: "courierPaneDragGhost"
        visible: !!root.paneDrag
        z: 1001
        x: Math.min(root.paneDragAt.x + 14, root.width - width - 6)
        y: Math.min(root.paneDragAt.y + 14, root.height - height - 6)
        width: ghostRow.implicitWidth + 24
        height: ghostRow.implicitHeight + 14
        radius: 8 * theme.corner
        color: root.paneHover ? theme.accent : theme.raised
        border.color: root.paneHover ? theme.accent : theme.border
        Row {
            id: ghostRow
            anchors.centerIn: parent
            spacing: 6
            Glyph {
                anchors.verticalCenter: parent.verticalCenter
                iconName: root.paneDrag && root.paneDrag.from === "local" ? "export" : "import"
                ink: root.paneHover ? theme.accentText : theme.text
            }
            Text {
                objectName: "courierPaneDragText"
                anchors.verticalCenter: parent.verticalCenter
                text: root.paneDrag ? root.paneDragText() : ""
                color: root.paneHover ? theme.accentText : theme.text
                font.pixelSize: 13
                font.weight: Font.DemiBold
            }
        }
    }

    // Files and folders dragged onto Courier upload to the folder browsed, or the upload folder.
    DropArea {
        id: uploadDrop
        objectName: "courierUploadDrop"
        anchors.fill: parent
        z: 1000
        readonly property bool welcome: containsDrag && root.canDropUpload
        onEntered: drag => drag.accepted = drag.hasUrls && root.canDropUpload
        onDropped: drop => {
            if (drop.hasUrls && root.uploadDropped(drop.urls))
                drop.acceptProposedAction()
        }

        Rectangle {
            objectName: "courierDropHighlight"
            anchors.fill: parent
            anchors.margins: 10
            // An empty list shown in the window is the drop target itself.
            visible: uploadDrop.welcome && !transfersEmpty.dropping && !folderEmpty.dropping
            radius: 12 * theme.corner
            color: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.14)
            border.width: 2
            border.color: theme.accent

            Rectangle {
                anchors.centerIn: parent
                width: Math.min(parent.width - 40, dropPrompt.implicitWidth + 36)
                height: dropPrompt.implicitHeight + 24
                radius: 10 * theme.corner
                color: theme.accent

                Row {
                    id: dropPrompt
                    anchors.centerIn: parent
                    spacing: 8
                    Glyph {
                        iconName: "export"
                        ink: theme.accentText
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, uploadDrop.width - 120)
                        text: qsTr("Drop to upload to %1").arg(root.dropFolder || qsTr("the upload folder"))
                        color: theme.accentText
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        elide: Text.ElideMiddle
                    }
                }
            }
        }
    }
}
