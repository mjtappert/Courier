"""Courier against a real SFTP server running on this computer (paramiko's server side), with a stand-in for the host
MediaFlo passes to the adapter. Needs paramiko and cryptography."""

import json
import os
import socket
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

import paramiko
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519
from paramiko.sftp import SFTP_OK, SFTP_FAILURE, SFTP_NO_SUCH_FILE

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import courier  # noqa: E402

USER, PASSWORD, CODE = "media", "s3cret", "123456"


class Handle(paramiko.SFTPHandle):
    def stat(self):
        return paramiko.SFTPAttributes.from_stat(os.fstat(self.readfile.fileno() if hasattr(self, "readfile") else self.writefile.fileno()))


class Folder(paramiko.SFTPServerInterface):
    """Serves one local folder as the whole server; the sign-in's home folder is /home."""
    root = None

    def __init__(self, server, *args, **kwargs):
        super().__init__(server, *args, **kwargs)

    def local(self, path):
        path = self.canonicalize(path)
        return os.path.join(self.root, path.lstrip("/"))

    def canonicalize(self, path):
        if not path.startswith("/"):
            path = "/home/" + path
        return os.path.normpath(path).replace("//", "/")

    def _error(self, error):
        return paramiko.SFTPServer.convert_errno(error.errno)

    def stat(self, path):
        try:
            return paramiko.SFTPAttributes.from_stat(os.stat(self.local(path)))
        except OSError as error:
            return self._error(error)

    lstat = stat

    def list_folder(self, path):
        try:
            folder = self.local(path)
            return [paramiko.SFTPAttributes.from_stat(os.stat(os.path.join(folder, name)), name) for name in os.listdir(folder)]
        except OSError as error:
            return self._error(error)

    def open(self, path, flags, attr):
        try:
            descriptor = os.open(self.local(path), flags | getattr(os, "O_BINARY", 0), 0o644)
        except OSError as error:
            return self._error(error)
        mode = "ab" if flags & os.O_APPEND else "wb" if flags & (os.O_WRONLY | os.O_RDWR) else "rb"
        if flags & os.O_RDWR:
            mode = "r+b"
        handle = Handle(flags)
        stream = os.fdopen(descriptor, mode)
        handle.readfile = stream
        handle.writefile = stream
        return handle

    def remove(self, path):
        try:
            os.remove(self.local(path))
        except OSError as error:
            return self._error(error)
        return SFTP_OK

    def rename(self, old, new):
        if os.path.exists(self.local(new)):
            return SFTP_FAILURE
        try:
            os.rename(self.local(old), self.local(new))
        except OSError as error:
            return self._error(error)
        return SFTP_OK

    def posix_rename(self, old, new):
        try:
            os.replace(self.local(old), self.local(new))
        except OSError as error:
            return self._error(error)
        return SFTP_OK

    def mkdir(self, path, attr):
        try:
            os.mkdir(self.local(path))
        except OSError as error:
            return self._error(error)
        return SFTP_OK

    def rmdir(self, path):
        try:
            os.rmdir(self.local(path))
        except OSError as error:
            return self._error(error)
        return SFTP_OK


class Server(paramiko.ServerInterface):
    def __init__(self, mode, public_key=None):
        self.mode, self.public_key = mode, public_key
        self.code_asked = False

    def get_allowed_auths(self, username):
        return {"password": "password", "key": "publickey", "2fa": "password,keyboard-interactive"}[self.mode]

    def check_auth_password(self, username, password):
        if username != USER or password != PASSWORD:
            return paramiko.AUTH_FAILED
        return paramiko.AUTH_PARTIALLY_SUCCESSFUL if self.mode == "2fa" else paramiko.AUTH_SUCCESSFUL

    def check_auth_publickey(self, username, key):
        if self.mode == "key" and username == USER and key == self.public_key:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_auth_interactive(self, username, submethods):
        if self.mode != "2fa":
            return paramiko.AUTH_FAILED
        query = paramiko.InteractiveQuery("Second factor", "Enter the code from your app.")
        query.add_prompt("Verification code: ", False)
        return query

    def check_auth_interactive_response(self, responses):
        return paramiko.AUTH_SUCCESSFUL if list(responses) == [CODE] else paramiko.AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED


class SFTPTestServer:
    """Accepts connections on a free local port until stopped, each in its own thread."""

    def __init__(self, folder, mode="password", public_key=None, host_key=None):
        self.folder, self.mode, self.public_key = folder, mode, public_key
        self.host_key = host_key or paramiko.Ed25519Key.from_private_key(_ed25519_pem())
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(5)
        self.port = self.listener.getsockname()[1]
        self.transports = []
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            transport = paramiko.Transport(client)
            transport.add_server_key(self.host_key)
            folder = type("RootedFolder", (Folder,), {"root": str(self.folder)})
            transport.set_subsystem_handler("sftp", paramiko.SFTPServer, folder)
            self.transports.append(transport)
            try:
                transport.start_server(server=Server(self.mode, self.public_key))
            except (paramiko.SSHException, EOFError, OSError):
                continue

    def stop(self):
        self.listener.close()
        for transport in self.transports:
            transport.close()


def _ed25519_pem():
    import io
    key = ed25519.Ed25519PrivateKey.generate()
    text = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
                             serialization.NoEncryption()).decode()
    return io.StringIO(text)


def make_key(path, passphrase=None):
    """Write an OpenSSH ed25519 private key to `path` and return its public half as a paramiko key."""
    key = ed25519.Ed25519PrivateKey.generate()
    encryption = serialization.BestAvailableEncryption(passphrase.encode()) if passphrase else serialization.NoEncryption()
    path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH, encryption))
    path.chmod(0o600)
    return paramiko.Ed25519Key(filename=str(path), password=passphrase)


class Host:
    """Stands in for MediaFlo's UploadHost."""

    def __init__(self, folder, secrets=None, interactive=True, answers=None, choices=None):
        self.data_folder = Path(folder)
        self.secrets = secrets or {}
        self.interactive = interactive
        self.answers = list(answers or [])
        self.choices = list(choices or [])
        self.cancelled = threading.Event()
        self.memory = {}
        self.reports, self.asked, self.chosen = [], [], []

    def report(self, status, fraction=None, speed=""):
        self.reports.append((status, fraction, speed))

    def secret(self, name):
        return self.secrets.get(name, "")

    def ask(self, title, text, secret=False):
        self.asked.append((title, text, secret))
        return self.answers.pop(0) if self.answers else None

    def choose(self, title, text, choices):
        self.chosen.append((title, text, choices))
        return self.choices.pop(0) if self.choices else None


class BackgroundHost(Host):
    """A host whose MediaFlo keeps running, so Courier queues its transfers."""
    background = True

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.activities, self.progress = [], []

    def activity(self, text, progress=None):
        self.activities.append(text)
        self.progress.append(progress)


def settled(host, timeout=10):
    queue = courier.transfers(host)
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        with queue.lock:
            if queue.workers == 0 and not any(item["state"] in courier.ACTIVE for item in queue.items):
                return queue
        time.sleep(0.02)
    raise AssertionError("the transfers did not finish")


class CourierTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        base = Path(self.temp.name)
        self.remote = base / "remote"
        (self.remote / "home").mkdir(parents=True)
        self.local = base / "local"
        self.local.mkdir()
        self.data = base / "data"
        self.data.mkdir()
        self.servers = []

    def tearDown(self):
        for server in self.servers:
            server.stop()
        self.temp.cleanup()

    def start(self, **kwargs):
        server = SFTPTestServer(self.remote, **kwargs)
        self.servers.append(server)
        return server

    def options(self, server, **changes):
        return {"host": "127.0.0.1", "port": server.port, "user": USER, "auth": "password", "folder": "/media",
                **changes}

    def file(self, relative, data=b"film data"):
        path = self.local / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return {"path": str(path), "relative": relative, "group": 0}

    def test_target_describes_the_server_without_connecting(self):
        self.assertEqual(courier.target({}), {"kind": "SFTP", "label": "Courier is not set up", "ready": False})
        self.assertEqual(courier.target({"host": "nas", "user": "me", "folder": "/media/"}),
                         {"kind": "SFTP", "label": "me@nas:/media", "ready": True})
        self.assertEqual(courier.target({"host": "nas", "port": "2222", "user": "me"})["label"], "me@nas:2222:~")

    def test_named_targets_preserve_legacy_selection_and_exclude_hidden_connections(self):
        legacy = {"host": "nas", "user": "me"}
        visible = dict(legacy, profileId="p1", profileName="Library", showInMoveTo=True)
        hidden = dict(legacy, profileId="p2", profileName="Archive", showInMoveTo=False)
        self.assertEqual(courier.targets(legacy), {"": legacy})
        self.assertEqual(courier.targets({"profiles": [visible, hidden]}), {"p1": visible})
        self.assertEqual(courier.target(visible)["label"], "Library — me@nas:~")

    def test_named_connection_uses_its_own_password(self):
        server = self.start()
        host = Host(self.data, {"password": "unrelated", "password-p1": PASSWORD}, choices=[1])
        entry = self.file("named.mkv")
        result = courier.upload([entry], self.options(server, profileId="p1"), host)
        self.assertEqual(result["uploaded"], [entry["path"]])

    def test_switching_profiles_does_not_retarget_unfinished_transfers(self):
        host = BackgroundHost(self.data)
        queue = courier.transfers(host)
        queue.options = {"host": "nas", "user": "me", "profileId": "p1"}
        queue.add("upload", "movie.mkv", "/video/movie.mkv")["state"] = "paused"
        other = dict(queue.options, profileId="p2")
        courier.query("status", other, host)
        self.assertEqual(queue.options["profileId"], "p1")
        with self.assertRaisesRegex(RuntimeError, "Finish or cancel"):
            queue.connect(other, host)
        self.assertEqual(queue.options["profileId"], "p1")
        with queue.submit, self.assertRaisesRegex(RuntimeError, "finish setting up"):
            courier.query("cancel", other, host)

    def test_password_upload_trusts_the_server_always_and_creates_folders(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[1])
        files = [self.file("Movies/Film (2020)/Film (2020).mkv", b"x" * 100_000), self.file("Movies/Film (2020)/poster.jpg")]
        result = courier.upload(files, self.options(server), host)
        self.assertEqual(result, {"uploaded": [f["path"] for f in files], "errors": {}, "removeLocal": False})
        self.assertEqual((self.remote / "media/Movies/Film (2020)/Film (2020).mkv").read_bytes(), b"x" * 100_000)
        self.assertFalse(list(self.remote.rglob("*.part")))
        self.assertIn(f"[127.0.0.1]:{server.port}", (self.data / "known_hosts").read_text())
        # Trusted for good: the next upload, even unattended, asks nothing.
        unattended = Host(self.data, {"password": PASSWORD}, interactive=False)
        again = courier.upload([self.file("other.srt")], self.options(server, afterUpload="delete"), unattended)
        self.assertEqual(again["errors"], {})
        self.assertTrue(again["removeLocal"])

    def test_unattended_upload_refuses_an_unknown_server(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, interactive=False)
        with self.assertRaisesRegex(RuntimeError, "not a trusted server"):
            courier.upload([self.file("a.mkv")], self.options(server), host)
        self.assertFalse((self.remote / "media").exists())

    def test_trust_once_lasts_for_the_session_only(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        courier.upload([self.file("a.mkv")], self.options(server), host)
        self.assertFalse((self.data / "known_hosts").exists())
        courier.upload([self.file("b.mkv")], self.options(server), host)
        self.assertEqual(len(host.chosen), 1)
        self.assertEqual(courier.forget_server_key(courier.settings(self.options(server)), host), True)

    def test_a_changed_server_key_stops_everything_until_forgotten(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[1])
        courier.upload([self.file("a.mkv")], self.options(server), host)
        server.host_key = paramiko.Ed25519Key.from_private_key(_ed25519_pem())
        with self.assertRaisesRegex(RuntimeError, "CHANGED"):
            courier.upload([self.file("b.mkv")], self.options(server), Host(self.data, {"password": PASSWORD}, choices=[1]))
        self.assertFalse((self.remote / "media/b.mkv").exists())
        self.assertIn("Forgot", courier.action("forget", self.options(server), host))
        fresh = Host(self.data, {"password": PASSWORD}, choices=[1])
        self.assertEqual(courier.upload([self.file("b.mkv")], self.options(server), fresh)["errors"], {})

    def test_existing_files_are_kept_unless_overwrite_is_on(self):
        server = self.start()
        (self.remote / "media").mkdir()
        (self.remote / "media/a.mkv").write_bytes(b"old")
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        entry = self.file("a.mkv", b"new")
        result = courier.upload([entry], self.options(server), host)
        self.assertIn("already on the server", result["errors"][entry["path"]])
        self.assertEqual((self.remote / "media/a.mkv").read_bytes(), b"old")
        result = courier.upload([entry], self.options(server, overwrite=True), host)
        self.assertEqual(result["errors"], {})
        self.assertEqual((self.remote / "media/a.mkv").read_bytes(), b"new")

    def test_key_with_a_passphrase_typed_when_not_saved(self):
        key_file = self.local / "id_ed25519"
        public = make_key(key_file, "phrase")
        server = self.start(mode="key", public_key=public)
        host = Host(self.data, answers=["phrase"], choices=[0])
        result = courier.upload([self.file("a.mkv")], self.options(server, auth="key", keyFile=str(key_file)), host)
        self.assertEqual(result["errors"], {})
        self.assertEqual(host.asked[0][0], "Key passphrase")
        saved = Host(self.data, {"passphrase": "phrase"}, choices=[0])
        self.assertEqual(courier.upload([self.file("b.mkv")], self.options(server, auth="key", keyFile=str(key_file)), saved)["errors"], {})

    def test_password_then_one_time_code(self):
        server = self.start(mode="2fa")
        host = Host(self.data, {"password": PASSWORD}, answers=[CODE], choices=[0])
        self.assertEqual(courier.upload([self.file("a.mkv")], self.options(server), host)["errors"], {})
        self.assertIn("Verification code", host.asked[0][1])
        host = Host(self.data, {"password": PASSWORD}, interactive=False)
        host.memory = {"trusted": set()}
        with self.assertRaises(RuntimeError):
            courier.upload([self.file("b.mkv")], self.options(server), host)

    def test_wrong_password_is_reported(self):
        server = self.start()
        host = Host(self.data, {"password": "wrong"}, choices=[0])
        with self.assertRaisesRegex(RuntimeError, "did not accept the sign-in"):
            courier.upload([self.file("a.mkv")], self.options(server), host)

    def test_cancelling_leaves_no_partial_file(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        original = host.report

        def report(status, fraction=None, speed=""):
            original(status, fraction, speed)
            if status.startswith("Uploading"):
                host.cancelled.set()

        host.report = report
        entry = self.file("big.mkv", os.urandom(3_000_000))
        result = courier.upload([entry], self.options(server), host)
        self.assertEqual(result["uploaded"], [])
        self.assertEqual(result["errors"], {entry["path"]: "cancelled"})
        self.assertFalse(list(self.remote.rglob("*.part")))
        self.assertFalse((self.remote / "media/big.mkv").exists())

    def test_names_cannot_leave_the_remote_folder(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        entry = {**self.file("a.mkv"), "relative": "../escape.mkv"}
        result = courier.upload([entry], self.options(server), host)
        self.assertIn("Unsafe name", result["errors"][entry["path"]])
        self.assertFalse((self.remote / "escape.mkv").exists())

    def test_test_action_checks_the_folder_can_be_written(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        self.assertIn("does not exist yet", courier.action("test", self.options(server), host))
        (self.remote / "media").mkdir()
        self.assertIn("ready for uploads", courier.action("test", self.options(server), host))
        self.assertEqual(list((self.remote / "media").iterdir()), [])
        self.assertIn("home", courier.action("test", self.options(server, folder="~"), host))

    def test_test_action_names_the_folders_inside_one_it_cannot_write_to(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        top = self.remote / "volume"
        (top / "video").mkdir(parents=True)
        (top / "@eaDir").mkdir()
        top.chmod(0o555)
        try:
            with self.assertRaises(RuntimeError) as raised:
                courier.action("test", self.options(server, folder="/volume"), host)
        finally:
            top.chmod(0o755)
        self.assertIn("cannot write to /volume", str(raised.exception))
        self.assertIn("/volume/video", str(raised.exception))
        self.assertNotIn("@eaDir", str(raised.exception))

    def test_browse_lists_folders_first_and_keeps_one_session(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        (self.remote / "media" / "Movies").mkdir(parents=True)
        (self.remote / "media" / "b.mkv").write_bytes(b"x" * 2048)
        (self.remote / "media" / ".hidden").write_bytes(b"")
        listing = json.loads(courier.action("browse", self.options(server), host))
        self.assertEqual((listing["path"], listing["root"], listing["home"]), ("/media", "/media", "/home"))
        self.assertEqual([(entry["name"], entry["folder"]) for entry in listing["entries"]], [("Movies", True), ("b.mkv", False)])
        self.assertEqual(listing["entries"][1]["size"], 2048)
        shown = json.loads(courier.action("browse", self.options(server, browsePath="/media", browseHidden=True), host))
        self.assertIn(".hidden", [entry["name"] for entry in shown["entries"]])
        self.assertEqual(len(server.transports), 1)
        self.assertEqual(json.loads(courier.action("browse", self.options(server, browsePath="/"), host))["path"], "/")

    def test_browse_starts_at_home_until_the_upload_folder_exists(self):
        server = self.start()
        host = Host(self.data, {"password": PASSWORD}, choices=[0])
        self.assertEqual(json.loads(courier.action("browse", self.options(server), host))["path"], "/home")
        with self.assertRaises(RuntimeError) as raised:
            courier.action("browse", self.options(server, browsePath="/missing"), host)
        self.assertIn("/missing does not exist", str(raised.exception))

    def test_local_listing_puts_folders_first_hides_dot_files_and_falls_back_home(self):
        base = Path(self.data) / "local-browse"
        (base / "Extras").mkdir(parents=True)
        (base / ".cache").mkdir()
        (base / "b.mkv").write_bytes(b"x" * 10)
        (base / "A.mkv").write_bytes(b"x" * 5)
        listed = json.loads(courier.query("local", {"localPath": str(base)}, None))
        self.assertEqual([entry["name"] for entry in listed["entries"]], ["Extras", "A.mkv", "b.mkv"])
        self.assertEqual(listed["entries"][1]["size"], 5)
        self.assertEqual(listed["parent"], str(base.parent))
        shown = courier.list_local({"localPath": str(base), "browseHidden": True})
        self.assertIn(".cache", [entry["name"] for entry in shown["entries"]])
        missing = courier.list_local({"localPath": str(base / "gone")})
        self.assertEqual(missing["path"], os.path.expanduser("~"))
        self.assertEqual(courier.list_local({"localPath": os.path.abspath(os.sep)})["parent"], "")

    def test_background_uploads_are_queued_sent_on_one_connection_and_staged_files_removed(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        files = [self.file(f"Show/Season 01/E{number}.mkv", bytes([number]) * 300_000) for number in range(3)]
        for entry in files:
            entry.update(root=str(self.local), staged=True)
        result = courier.upload(files, self.options(server, simultaneous=3), host)
        self.assertEqual(result["queued"], [entry["path"] for entry in files])
        self.assertEqual(result["uploaded"], [])
        queue = settled(host)
        for number in range(3):
            self.assertEqual((self.remote / f"media/Show/Season 01/E{number}.mkv").read_bytes(), bytes([number]) * 300_000)
        self.assertEqual(len(server.transports), 1)
        self.assertFalse((self.local / "Show").exists())
        self.assertEqual(queue.status()["counts"]["done"], 3)
        self.assertEqual(host.activities[-1], "")
        self.assertFalse(json.loads((self.data / "transfers.json").read_text())["items"])

    def test_activity_shows_the_transfer_speed_and_passes_the_progress(self):
        host = BackgroundHost(self.data)
        queue = courier.transfers(host)
        queue.items = [{"id": 1, "kind": "upload", "state": "running", "local": "a.mkv", "remote": "/a.mkv",
                        "size": 400, "done": 100, "rate": 2_000_000.0}]
        queue.show_activity()
        self.assertIn("Uploading 1 file (25%) · ", host.activities[-1])
        self.assertIn(courier.human_speed(2_000_000.0), host.activities[-1])
        self.assertEqual(host.progress[-1], 0.25)

    def test_activity_still_reaches_a_mediaflo_that_takes_only_the_text(self):
        class OlderHost(Host):
            background = True

            def __init__(self, *args):
                super().__init__(*args)
                self.activities = []

            def activity(self, text):
                self.activities.append(text)

        host = OlderHost(self.data)
        courier.Quiet(host).activity("Uploading 1 file (25%)", 0.25)
        self.assertEqual(host.activities, ["Uploading 1 file (25%)"])

    def test_a_paused_upload_goes_on_from_its_part_file_after_a_restart(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        data = os.urandom(3 * courier.CHUNK + 5)
        entry = self.file("Movies/Film.mkv", data)
        queue = courier.transfers(host)
        moved = queue.moved

        def pause_after_one_chunk(item, count):
            if item["done"] == 0:
                item["stop"] = "pause"
            moved(item, count)

        queue.moved = pause_after_one_chunk
        courier.upload([entry], self.options(server), host)
        settled(host)
        self.assertEqual((self.remote / "media/Movies/Film.mkv.part").stat().st_size, courier.CHUNK)
        self.assertEqual(queue.status()["counts"]["paused"], 1)
        # MediaFlo quits and starts again: a fresh queue reads the saved one.
        restarted = BackgroundHost(self.data, {"password": PASSWORD})
        restarted.memory["trusted"] = host.memory.get("trusted", set())
        courier.resume(self.options(server), restarted)
        again = courier.transfers(restarted)
        self.assertEqual(again.status()["counts"]["paused"], 1)
        sent = []
        again.moved = lambda item, count: (sent.append(count), courier.Transfers.moved(again, item, count))
        status = json.loads(courier.query("resume", self.options(server), restarted))
        self.assertIn(status["items"][0]["state"], ("queued", "running", "done"))
        settled(restarted)
        self.assertEqual((self.remote / "media/Movies/Film.mkv").read_bytes(), data)
        self.assertEqual(sum(sent), len(data) - courier.CHUNK)

    def test_cancelling_a_queued_download_removes_it_and_its_part_file(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        (self.remote / "media").mkdir()
        (self.remote / "media/a.mkv").write_bytes(b"a" * 1000)
        queue = courier.transfers(host)
        queue.start = lambda: None  # keep it queued
        courier.action("download", self.options(server, downloadPaths=["/media/a.mkv"], downloadFolder=str(self.local)), host)
        (self.local / "a.mkv.part").write_bytes(b"a")
        status = json.loads(courier.query("cancel", self.options(server), host))
        self.assertEqual(status["counts"]["cancelled"], 1)
        self.assertFalse((self.local / "a.mkv.part").exists())
        self.assertEqual(json.loads(courier.query("clear", self.options(server), host))["items"], [])
        history = json.loads(courier.query("status", self.options(server), host))["history"]
        self.assertEqual([(entry["name"], entry["state"], entry["kind"]) for entry in history], [("a.mkv", "cancelled", "download")])
        self.assertIsInstance(history[0]["time"], int)
        restarted = courier.Transfers(host)
        self.assertEqual(restarted.history[0]["name"], "a.mkv")
        self.assertEqual(json.loads(courier.query("clearHistory", self.options(server), host))["history"], [])

    def test_dropped_files_and_folders_upload_into_the_folder_browsed_and_stay_here(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        film = self.file("Film 100%.mkv", b"f" * 5000)["path"]
        self.file("Show/Season 01/E01.mkv", b"e" * 3000)
        self.file("Show/Season 01/E02.mkv.part", b"partial")
        (self.remote / "media/Kids").mkdir(parents=True)
        answer = json.loads(courier.action("upload", self.options(
            server, uploadFolder="/media/Kids", afterUpload="delete",
            uploadPaths=[Path(film).as_uri(), str(self.local / "Show"), "https://example.com/a.mkv"]), host))
        self.assertEqual((answer["queued"], answer["folder"]), (2, "/media/Kids"))
        self.assertEqual(list(answer["errors"]), ["https://example.com/a.mkv"])
        settled(host)
        self.assertEqual((self.remote / "media/Kids/Film 100%.mkv").read_bytes(), b"f" * 5000)
        history = json.loads(courier.query("status", self.options(server), host))["history"]
        self.assertEqual(sorted((entry["name"], entry["state"]) for entry in history),
                         [("E01.mkv", "done"), ("Film 100%.mkv", "done")])
        self.assertEqual((self.remote / "media/Kids/Show/Season 01/E01.mkv").read_bytes(), b"e" * 3000)
        self.assertFalse((self.remote / "media/Kids/Show/Season 01/E02.mkv.part").exists())
        self.assertTrue(Path(film).exists())
        # Without a folder they go to the upload folder.
        other = self.file("other.mkv")["path"]
        self.assertEqual(json.loads(courier.action("upload", self.options(server, uploadPaths=[other]), host))["folder"], "/media")
        settled(host)
        self.assertTrue((self.remote / "media/other.mkv").exists())
        with self.assertRaisesRegex(RuntimeError, "not a file or folder"):
            courier.action("upload", self.options(server, uploadPaths=[str(self.local / "missing.mkv")]), host)

    def test_measuring_a_download_totals_files_inside_folders_without_queueing_them(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        (self.remote / "media/Show/Season 01").mkdir(parents=True)
        (self.remote / "media/Show/Season 01/a.mkv").write_bytes(b"a" * 1000)
        (self.remote / "media/Show/b.mkv").write_bytes(b"b" * 500)
        (self.remote / "media/film.mkv").write_bytes(b"c" * 250)
        answer = json.loads(courier.action("measure", self.options(
            server, downloadPaths=["/media/Show", "/media/film.mkv", "/media/missing"], downloadFolder=str(self.local)), host))
        self.assertEqual((answer["files"], answer["bytes"], answer["picked"]), (3, 1750, 3))
        self.assertEqual(list(answer["errors"]), ["/media/missing"])
        self.assertGreater(answer["free"], 0)
        self.assertEqual(courier.transfers(host).status()["items"], [])

    def test_downloads_keep_files_already_here_unless_overwrite_downloads_is_on(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        (self.remote / "media").mkdir()
        (self.remote / "media/a.mkv").write_bytes(b"server")
        downloads = self.local / "downloads"
        downloads.mkdir()
        (downloads / "a.mkv").write_bytes(b"mine")
        fetch = dict(downloadPaths=["/media/a.mkv"], downloadFolder=str(downloads))
        courier.action("download", self.options(server, **fetch), host)
        queue = settled(host)
        failed = [item for item in queue.status()["items"] if item["state"] == "failed"]
        self.assertIn("Replace files already on this computer", failed[0]["error"])
        self.assertEqual((downloads / "a.mkv").read_bytes(), b"mine")
        courier.query("clear", self.options(server), host)
        courier.action("download", self.options(server, overwriteDownloads=True, **fetch), host)
        settled(host)
        self.assertEqual((downloads / "a.mkv").read_bytes(), b"server")
        self.assertFalse((downloads / "a.mkv.part").exists())

    def test_a_reprocessed_download_replaces_its_original_and_prunes_empty_folders(self):
        server = self.start()
        host = BackgroundHost(self.data, {"password": PASSWORD}, choices=[1])
        original = self.remote / "media/Kids/Show/Season 01/show.s01e01.mkv"
        original.parent.mkdir(parents=True)
        original.write_bytes(b"old" * 1000)
        (self.remote / "media/Kids/keep.txt").write_bytes(b"")
        downloads = self.local / "downloads"
        downloads.mkdir()
        answer = json.loads(courier.action("download", self.options(server, downloadPaths=["/media/Kids/Show"],
                                                                     downloadFolder=str(downloads)), host))
        self.assertEqual(answer["queued"], 1)
        queue = settled(host)
        local = downloads / "Kids/Show/Season 01/show.s01e01.mkv"
        self.assertEqual(local.read_bytes(), b"old" * 1000)
        self.assertEqual(queue.status()["finished"], [str(local)])
        courier.query("taken", self.options(server, files=[str(local)]), host)
        self.assertEqual(queue.status()["finished"], [])
        # MediaFlo renames it into the save location, and uploads it.
        saved = self.local / "library/Kids/Show/Season 01/Show - S01E01.mkv"
        saved.parent.mkdir(parents=True)
        local.replace(saved)
        entry = {"path": str(saved), "relative": "Kids/Show/Season 01/Show - S01E01.mkv", "group": 0,
                 "source": str(local), "root": str(self.local / "library"), "staged": False}
        courier.upload([entry], self.options(server), host)
        settled(host)
        self.assertEqual((self.remote / "media/Kids/Show/Season 01/Show - S01E01.mkv").read_bytes(), b"old" * 1000)
        self.assertFalse(original.exists())
        self.assertTrue((self.remote / "media/Kids/Show/Season 01").exists())
        self.assertFalse(saved.exists())
        self.assertFalse((self.local / "library/Kids").exists())
        self.assertEqual(json.loads((self.data / "downloads.json").read_text()), {})


if __name__ == "__main__":
    unittest.main()
