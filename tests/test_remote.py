"""Courier shares its transfers, a few settings and its main actions with MediaFlo on the user's other computers.

Needs MediaFlo 1.17.0 or later, found beside this checkout or at $MEDIAFLO; skipped otherwise. Nothing connects to a
server: the transfer queue is filled by hand and never started.
Run with: QT_QPA_PLATFORM=offscreen python -m unittest discover -s tests"""
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
os.environ.setdefault("PYTHON_KEYRING_BACKEND", "keyring.backends.null.Keyring")
HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, os.environ.get("MEDIAFLO", str(HERE.parent / "MediaFlo")))

try:
    from PySide6.QtCore import QSettings, qInstallMessageHandler
    from PySide6.QtQml import QQmlEngine, QQmlExpression
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication
    from mediaflo import plugin_upload
    from mediaflo.plugins import load_plugin
    from mediaflo.transcode import TranscoderDialog
except ImportError as error:
    raise unittest.SkipTest(f"MediaFlo is not available: {error}")

APP = QApplication.instance() or QApplication([])

CONNECTIONS = {"profileSerial": 2, "profiles": [
    {"profileId": "p1", "profileName": "Home", "host": "home.example", "port": "22", "user": "media", "auth": "agent",
     "folder": "/srv/media", "showInMoveTo": True},
    {"profileId": "p2", "profileName": "Office", "host": "office.example", "port": "22", "user": "worker",
     "auth": "agent", "folder": "/data", "showInMoveTo": True}]}


def walk(item):
    yield item
    for child in item.childItems():
        yield from walk(child)


class RemoteTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        state = patch("mediaflo.appsettings.state_root", return_value=self.folder / "state")
        state.start()
        self.addCleanup(state.stop)
        self.messages = []
        previous = qInstallMessageHandler(lambda _kind, _context, message: self.messages.append(message))
        self.addCleanup(qInstallMessageHandler, previous)
        self.settings = QSettings(str(self.folder / "settings.ini"), QSettings.Format.IniFormat)
        self.dialog = TranscoderDialog(load_plugin(HERE), self.settings)
        self.addCleanup(self.dialog.close_for_shutdown)
        if "remoteControl" not in self.dialog.state:
            self.skipTest("This MediaFlo can't be controlled from another computer.")
        if not self.dialog.state.get("uploadTargets"):
            self.skipTest("This MediaFlo can't keep several connections.")
        host = plugin_upload.UploadHost(self.dialog.plugin, background=True)
        self.addCleanup(plugin_upload._MEMORY.pop, host.identifier, None)
        self.queue = plugin_upload.cached_upload(self.dialog.plugin).transfers(host)
        self.queue.start = lambda: None
        top = self.dialog.view.rootObject()
        self.root = next((item for item in walk(top) if item.property("transferState") is not None), top)
        self.assertTrue(self.dialog.savePluginSettings(CONNECTIONS))
        self.evaluate("root.restoreConnection()")
        self.fill()

    def evaluate(self, expression):
        value = QQmlExpression(QQmlEngine.contextForObject(self.root), self.root, expression).evaluate()
        value = value[0] if isinstance(value, tuple) else value
        return value.toVariant() if hasattr(value, "toVariant") else value

    def fill(self):
        for name, state in (("Heat.mkv", "running"), ("Alien.mkv", "failed"), ("Up.mkv", "done")):
            item = self.queue.add("upload", str(self.folder / name), "/srv/media/Movies/" + name, size=1000, done=250)
            item["state"] = state
            item["error"] = "The server refused it." if state == "failed" else ""
        self.ids = {item["local"].rsplit("/", 1)[-1]: str(item["id"]) for item in self.queue.items}
        self.evaluate("root.queryTransfers('status')")

    def panel(self):
        return self.dialog.remote_panel

    def states(self):
        return {Path(item["local"]).name: item["state"] for item in self.queue.items}

    def test_shares_the_queue_settings_and_actions_without_secrets(self):
        panel = self.panel()
        self.assertIn("Sending 1", panel["summary"])
        self.assertIn("1 failed", panel["summary"])
        self.assertIn("Home", panel["summary"])
        rows = {item["title"]: item for item in panel["items"]}
        self.assertEqual((rows["Heat.mkv"]["level"], rows["Heat.mkv"]["progress"]), ("info", 0.25))
        self.assertEqual((rows["Alien.mkv"]["level"], rows["Alien.mkv"]["detail"]), ("bad", "The server refused it."))
        self.assertEqual((rows["Up.mkv"]["level"], rows["Up.mkv"]["progress"]), ("good", 1))
        self.assertEqual([(setting["key"], setting["value"]) for setting in panel["settings"]],
                         [("connection", "p1"), ("folder", "/srv/media"), ("simultaneous", "1"), ("overwrite", False),
                          ("afterUpload", "keep")])
        self.assertEqual([action["key"] for action in panel["actions"]],
                         ["send", "sendFolder", "retry", "remove", "pauseAll", "resumeAll", "cancelAll", "clear"])
        self.assertEqual({action["key"]: action["pick"] for action in panel["actions"] if action["pick"]},
                         {"send": "files", "sendFolder": "folder"})
        shared = repr(panel)
        for secret in ("home.example", "office.example", "media@", "worker"):
            self.assertNotIn(secret, shared)

    def test_settings_change_and_are_saved(self):
        self.assertEqual(self.dialog.remote_request({"setting": "folder", "value": "/srv/films"}), (True, "Changed Upload folder."))
        self.assertTrue(self.dialog.remote_request({"setting": "simultaneous", "value": "3"})[0])
        self.assertTrue(self.dialog.remote_request({"setting": "overwrite", "value": True})[0])
        self.assertTrue(self.dialog.remote_request({"setting": "afterUpload", "value": "delete"})[0])
        self.assertFalse(self.dialog.remote_request({"setting": "simultaneous", "value": "9"})[0])
        saved = self.dialog.state["pluginSettings"]["profiles"][0]
        self.assertEqual((saved["folder"], saved["simultaneous"], saved["overwrite"], saved["afterUpload"]),
                         ("/srv/films", 3, True, "delete"))
        self.assertEqual([setting["value"] for setting in self.panel()["settings"]][1:], ["/srv/films", "3", True, "delete"])

        self.assertTrue(self.dialog.remote_request({"setting": "connection", "value": "p2"})[0])
        self.assertEqual(self.evaluate("root.connectionId"), "p2")
        self.assertEqual(self.panel()["settings"][1]["value"], "/data")

        self.evaluate("root.dirty = true")
        ok, message = self.dialog.remote_request({"setting": "folder", "value": "/elsewhere"})
        self.assertFalse(ok)
        self.assertEqual(self.dialog.state["pluginSettings"]["profiles"][1]["folder"], "/data")

    def test_transfers_are_retried_removed_and_cleared(self):
        self.assertEqual(self.dialog.remote_request({"action": "retry", "items": [self.ids["Heat.mkv"]]}),
                         (False, "None of those transfers is paused or failed."))
        self.assertTrue(self.dialog.remote_request({"action": "retry", "items": [self.ids["Alien.mkv"]]})[0])
        self.assertEqual(self.states()["Alien.mkv"], "queued")
        self.assertTrue(self.dialog.remote_request({"action": "remove", "items": [self.ids["Alien.mkv"], self.ids["Up.mkv"]]})[0])
        self.assertEqual(self.states(), {"Heat.mkv": "running", "Alien.mkv": "cancelled"})
        self.assertTrue(self.dialog.remote_request({"action": "clear"})[0])
        self.assertEqual(self.states(), {"Heat.mkv": "running"})
        self.assertEqual([item["title"] for item in self.panel()["items"]], ["Heat.mkv"])
        self.assertFalse(self.dialog.remote_request({"action": "clear"})[0])
        self.assertTrue(self.dialog.remote_request({"action": "pauseAll"})[0])
        self.assertEqual(self.queue.items[0].get("stop"), "pause")

    def test_files_are_sent_to_the_upload_folder(self):
        video = self.folder / "Ronin.mkv"
        video.write_bytes(b"video")
        sent = []
        with patch.object(TranscoderDialog, "runUploadAction", lambda _self, name, options: sent.append((name, dict(options))) or True):
            ok, message = self.dialog.remote_request({"action": "send", "paths": [str(video)]})
        if not sent:
            self.skipTest("runUploadAction can't be replaced in this PySide.")
        self.assertEqual((ok, message), (True, "Sending Ronin.mkv to /srv/media."))
        name, options = sent[0]
        self.assertEqual((name, options["uploadPaths"], options["uploadFolder"]), ("upload", [str(video)], "/srv/media"))

    def test_the_upload_folder_is_browsed_on_the_server_without_changing_the_window(self):
        import json
        if not self.dialog.state.get("remoteFolders"):
            self.skipTest("This MediaFlo can't browse a plugin's folders from another computer.")
        folder = next(setting for setting in self.panel()["settings"] if setting["key"] == "folder")
        self.assertEqual((folder["type"], folder["browse"], folder["listing"]), ("folder", True, None))
        page = self.evaluate("root.transfersPage")
        sent = []
        with patch.object(TranscoderDialog, "runUploadAction", lambda _self, name, options: sent.append((name, dict(options))) or True):
            self.assertEqual(self.dialog.remote_request({"browse": "folder", "path": ""}), (True, ""))
        if not sent:
            self.skipTest("runUploadAction can't be replaced in this PySide.")
        name, options = sent[0]
        self.assertEqual((name, options["browsePath"]), ("browse", "/srv/media"))
        listing = next(setting for setting in self.panel()["settings"] if setting["key"] == "folder")["listing"]
        self.assertTrue(listing["loading"])

        answer = {"path": "/srv/media", "root": "/srv/media", "home": "/home/media", "more": 0,
                  "entries": [{"name": "Movies", "folder": True}, {"name": "TV", "folder": True}, {"name": "a.mkv", "folder": False}]}
        self.dialog.set_state(uploadAction={"name": "browse", "running": True, "ok": True, "text": ""})
        self.dialog.set_state(uploadAction={"name": "browse", "running": False, "ok": True, "text": json.dumps(answer)})
        listing = next(setting for setting in self.panel()["settings"] if setting["key"] == "folder")["listing"]
        self.assertEqual((listing["path"], listing["parent"], listing["loading"]), ("/srv/media", "/srv", False))
        self.assertEqual([entry["path"] for entry in listing["folders"]], ["/srv/media/Movies", "/srv/media/TV"])
        # The window here keeps what it showed.
        self.assertIsNone(self.evaluate("root.listing"))
        self.assertEqual(self.evaluate("root.transfersPage"), page)

        self.assertTrue(self.dialog.remote_request({"setting": "folder", "value": "/srv/media/TV"})[0])
        folder = next(setting for setting in self.panel()["settings"] if setting["key"] == "folder")
        self.assertEqual((folder["value"], folder["listing"]), ("/srv/media/TV", None))
        self.assertEqual(self.dialog.state["pluginSettings"]["profiles"][0]["folder"], "/srv/media/TV")

    def test_no_qml_warnings(self):
        QTest.qWait(50)
        self.dialog.remote_request({"setting": "folder", "value": "/srv/films"})
        self.dialog.remote_request({"setting": "connection", "value": "p2"})
        self.dialog.remote_request({"action": "remove", "items": [self.ids["Alien.mkv"]]})
        self.dialog.remote_request({"action": "clear"})
        QTest.qWait(50)
        warnings = [message for message in self.messages if "Courier.qml" in message]
        self.assertEqual(warnings, [])


if __name__ == "__main__":
    unittest.main()
