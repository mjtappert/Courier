"""Courier's window in MediaFlo: the back button, the empty states and the status pills.

Needs MediaFlo 1.17.0 or later, found beside this checkout or at $MEDIAFLO; skipped otherwise. Nothing connects to a
server. Run with: QT_QPA_PLATFORM=offscreen python -m unittest discover -s tests"""
import json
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
    from PySide6.QtCore import QMetaObject, QSettings, qInstallMessageHandler
    from PySide6.QtQml import QQmlEngine, QQmlExpression
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication
    from mediaflo.plugins import load_plugin
    from mediaflo.transcode import TranscoderDialog
except ImportError as error:
    raise unittest.SkipTest(f"MediaFlo is not available: {error}")

APP = QApplication.instance() or QApplication([])

SERVER = {"profileSerial": 2, "profiles": [
    {"profileId": "p1", "profileName": "Home", "host": "home.example", "port": "22", "user": "media", "auth": "agent",
     "folder": "/srv/media", "showInMoveTo": True}]}


def walk(item):
    yield item
    for child in item.childItems():
        yield from walk(child)


class WindowTests(unittest.TestCase):
    def open(self, settings=None):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        state = patch("mediaflo.appsettings.state_root", return_value=Path(folder.name) / "state")
        state.start()
        self.addCleanup(state.stop)
        # Nothing connects: browsing and the other actions are only asked for, and the tests set what they report.
        ran = patch.object(TranscoderDialog, "runUploadAction", lambda _self, name, options: True)
        ran.start()
        self.addCleanup(ran.stop)
        self.messages = []
        previous = qInstallMessageHandler(lambda _kind, _context, message: self.messages.append(message))
        self.addCleanup(qInstallMessageHandler, previous)
        store = QSettings(str(Path(folder.name) / "settings.ini"), QSettings.Format.IniFormat)
        self.dialog = TranscoderDialog(load_plugin(HERE), store)
        self.addCleanup(self.dialog.close_for_shutdown)
        if not self.dialog.state.get("uploadTargets"):
            self.skipTest("This MediaFlo can't keep several connections.")
        if settings:
            self.assertTrue(self.dialog.savePluginSettings(settings))
        top = self.dialog.view.rootObject()
        self.root = next((item for item in walk(top) if item.property("transferState") is not None), top)
        self.top = top
        self.evaluate("root.restoreConnection()")
        QTest.qWait(50)

    def evaluate(self, expression):
        value = QQmlExpression(QQmlEngine.contextForObject(self.root), self.root, expression).evaluate()
        value = value[0] if isinstance(value, tuple) else value
        return value.toVariant() if hasattr(value, "toVariant") else value

    def find(self, name, visible=True):
        for item in walk(self.top):
            if item.property("objectName") == name and (not visible or item.isVisible()):
                return item
        return None

    def click(self, name):
        item = self.find(name)
        self.assertIsNotNone(item, f"{name} is not showing")
        self.assertTrue(QMetaObject.invokeMethod(item, "click"))
        QTest.qWait(30)

    def test_settings_have_a_back_button_that_names_where_it_goes(self):
        self.open(SERVER)
        self.evaluate("root.showSettings = false")
        QTest.qWait(30)
        self.assertIsNone(self.find("backButton"))
        self.evaluate("root.showSettings = true")
        QTest.qWait(30)
        self.assertEqual(self.find("backButton").property("text"), "Back to the server")
        self.evaluate("root.transfersPage = true")
        QTest.qWait(30)
        self.assertEqual(self.find("backButton").property("text"), "Back to the transfers")
        self.click("backButton")
        self.assertFalse(self.evaluate("root.showSettings"))
        self.assertTrue(self.evaluate("root.transfersPage"))

    def test_the_empty_state_with_no_server_opens_the_settings(self):
        self.open()
        self.evaluate("root.showSettings = false")
        QTest.qWait(30)
        button = self.find("courierFolderEmptyAction")
        self.assertIsNotNone(button)
        self.assertEqual(button.property("text"), "Open settings")
        self.assertTrue(button.property("primary"))
        self.click("courierFolderEmptyAction")
        self.assertTrue(self.evaluate("root.showSettings"))

    def test_the_empty_transfers_offer_to_browse_the_server(self):
        self.open(SERVER)
        self.evaluate("root.openTransfers()")
        QTest.qWait(30)
        self.assertEqual(self.find("courierTransfersEmptyAction").property("text"), "Browse the server")
        self.click("courierTransfersEmptyAction")
        self.assertFalse(self.evaluate("root.transfersPage"))

    def test_reading_a_folder_shows_a_busy_empty_state_and_the_progress_strip(self):
        self.open(SERVER)
        self.evaluate("root.showSettings = false")
        self.dialog.set_state(uploadAction={"name": "browse", "running": True, "ok": True, "text": "Reading /srv", "progress": 0.5})
        QTest.qWait(30)
        self.assertTrue(self.find("courierProgress").isVisible())
        self.assertEqual(self.find("courierProgressText").property("text"), "Reading /srv")
        self.assertEqual(self.find("courierPercent").property("text").replace("\u00a0", " "), "50 %")
        self.assertEqual(self.find("courierStatusPill").property("level"), "info")
        empty = self.find("courierFolderEmpty")
        self.assertTrue(empty.property("busy"))
        self.assertEqual(empty.property("title"), "Reading the folder\u2026")
        self.dialog.set_state(uploadAction={"name": "browse", "running": False, "ok": True, "text": json.dumps(
            {"path": "/srv", "root": "/srv", "home": "/srv", "more": 0, "entries": []}), "progress": -1})
        QTest.qWait(30)
        self.assertIsNone(self.find("courierProgress"))

    def test_status_levels_are_documented_ones(self):
        self.open(SERVER)
        levels = {state: self.evaluate(f"root.stateLevel('{state}')") for state in
                  ("queued", "running", "paused", "failed", "done", "cancelled")}
        self.assertEqual(levels, {"queued": "muted", "running": "info", "paused": "warning", "failed": "bad",
                                  "done": "good", "cancelled": "muted"})
        self.assertEqual(self.find("courierSftp", visible=False).property("level"), "remote")
        self.dialog.set_state(uploadAction={"name": "test", "running": False, "ok": False, "text": "No route", "progress": -1})
        self.evaluate("root.showAction = true; root.showSettings = true")
        QTest.qWait(30)
        self.assertEqual(self.find("courierStatusPill").property("level"), "bad")
        self.dialog.set_state(uploadAction={"name": "test", "running": False, "ok": True, "text": "Connected", "progress": -1})
        QTest.qWait(30)
        self.assertEqual(self.find("courierStatusPill").property("level"), "good")

    def test_the_forget_key_button_is_in_the_server_card_not_the_footer(self):
        self.open(SERVER)
        self.evaluate("root.showSettings = true")
        QTest.qWait(30)
        forget = self.find("forgetKeyButton")
        self.assertIsNotNone(forget)
        self.assertTrue(forget.property("danger"))
        footer = self.find("saveButton").parentItem()
        self.assertNotIn(forget, list(walk(footer)))

    def test_no_qml_warnings(self):
        self.open(SERVER)
        for page in ("root.showSettings = true", "root.showSettings = false; root.openTransfers()", "root.transfersPage = false"):
            self.evaluate(page)
            QTest.qWait(50)
        self.assertEqual([m for m in self.messages if "Courier.qml" in m], [])


if __name__ == "__main__":
    unittest.main()
