"""Courier: upload the files MediaFlo applies to a server over SFTP.

MediaFlo loads this file as the plugin's upload adapter and calls, on a worker thread:

- target(options): where files go, for the window to show; fast and offline.
- upload(files, options, host): send the files. When host.background is true (MediaFlo keeps running), Courier signs
  in, puts them in its transfer queue and returns them as "queued" at once; otherwise it sends them before returning.
- action(name, options, host): "test" signs in and checks the remote folder; "forget" drops the saved server key;
  "browse" lists the folder options["browsePath"] (the upload folder when empty) as JSON for the window's browser;
  "download" queues options["downloadPaths"] to download into options["downloadFolder"] for MediaFlo to reprocess;
  "signin" signs in again, with questions answered, and retries the transfers that could not sign in on their own.
- query(name, options, host): quick, on the window's thread: the transfer queue's "status", and "pause", "resume",
  "cancel" and "clear" for some or all transfers; "local" lists a folder on this computer.
- resume(options, host): when MediaFlo starts, carry on with the transfers left unfinished.

The transfer queue sends one file at a time, or up to five (the simultaneous setting), on Courier's own threads. A
paused or interrupted file goes on from its .part file, and unfinished transfers carry on after a restart.

Downloaded files are remembered. When MediaFlo uploads one again, Courier can delete the original on the server
(replaceDownloaded) and ask MediaFlo to remove the local copy (removeDownloaded).

`options` are the settings saved in Courier's window. Passwords and passphrases are never in `options`; they live in
the system keyring and are read with host.secret().
"""

import base64
import hashlib
import json
import os
import posixpath
import shutil
import socket
import stat
import threading
import time
from pathlib import Path
from urllib.parse import urlparse
from urllib.request import url2pathname

TIMEOUT = 20
DEFAULT_PORT = 22
# A browsing session stays open between clicks for this long, in seconds, so each folder opens quickly.
BROWSE_IDLE = 300
BROWSE_LIMIT = 2000
MAX_SIMULTANEOUS = 5


class Cancelled(Exception):
    pass


def _paramiko():
    try:
        import paramiko
    except ImportError as error:
        raise RuntimeError("Courier needs the paramiko package, which MediaFlo 1.13.4 and later include. Update MediaFlo, "
                           "or install paramiko for the Python that runs it (on Arch: sudo pacman -S python-paramiko).") from error
    return paramiko


def settings(options):
    """The connection settings from `options`, cleaned up."""
    try:
        port = int(options.get("port") or DEFAULT_PORT)
    except (TypeError, ValueError):
        port = 0
    folder = str(options.get("folder") or "").strip()
    return {
        "host": str(options.get("host") or "").strip(),
        "profileId": str(options.get("profileId") or ""),
        "port": port,
        "user": str(options.get("user") or "").strip(),
        "auth": str(options.get("auth") or "password"),
        "keyFile": str(options.get("keyFile") or "").strip(),
        "folder": folder.rstrip("/") or ("/" if folder.startswith("/") else ""),
        "overwrite": bool(options.get("overwrite")),
        "overwriteDownloads": bool(options.get("overwriteDownloads")),
        "afterUpload": "delete" if options.get("afterUpload") == "delete" else "keep",
        "replaceDownloaded": options.get("replaceDownloaded", True) is not False,
        "removeDownloaded": options.get("removeDownloaded", True) is not False,
        "simultaneous": simultaneous(options.get("simultaneous")),
    }


def simultaneous(value):
    try:
        return min(max(int(value), 1), MAX_SIMULTANEOUS)
    except (TypeError, ValueError):
        return 1


def problem(found):
    """Why these settings cannot connect yet, or ""."""
    if not found["host"]:
        return "Enter the server's address."
    if not 1 <= found["port"] <= 65535:
        return "The port must be a number from 1 to 65535."
    if not found["user"]:
        return "Enter the user name to sign in as."
    if found["auth"] not in ("password", "key", "agent", "interactive"):
        return "Choose how to sign in."
    if found["auth"] == "key" and not found["keyFile"]:
        return "Choose the private key file to sign in with."
    return ""


def address(found):
    """user@host:/folder, with the port when it is not 22."""
    server = found["host"] if found["port"] == DEFAULT_PORT else f"{found['host']}:{found['port']}"
    return f"{found['user']}@{server}:{found['folder'] or '~'}"


def target(options):
    found = settings(options)
    if problem(found):
        return {"kind": "SFTP", "label": "Courier is not set up", "ready": False}
    label = address(found)
    if options.get("profileName"):
        label = f"{options['profileName']} — {label}"
    return {"kind": "SFTP", "label": label, "ready": True}


def targets(options):
    """Only configured connections opted into MediaFlo's Move To menu."""
    profiles = options.get("profiles")
    if profiles is None:
        return {"": options} if not problem(settings(options)) else {}
    return {entry["profileId"]: entry for entry in profiles
            if entry.get("showInMoveTo") and not problem(settings(entry))}


def secret_name(found, name):
    return f"{name}-{found['profileId']}" if found["profileId"] else name


# Server keys -------------------------------------------------------------------------------------------------------

def fingerprint(key):
    """The key's SHA-256 fingerprint as OpenSSH shows it."""
    return "SHA256:" + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip("=")


def known_name(found):
    return found["host"] if found["port"] == DEFAULT_PORT else f"[{found['host']}]:{found['port']}"


def known_hosts(host):
    paramiko = _paramiko()
    path = Path(host.data_folder) / "known_hosts"
    keys = paramiko.HostKeys()
    if path.is_file():
        keys.load(str(path))
    return keys, path


def preferred_key_types(transport, stored):
    """Ask for the kind of key already trusted for this server first, so a server with several keys shows that one."""
    if not stored:
        return
    options = transport.get_security_options()
    names = set(stored)
    if "ssh-rsa" in names:
        names |= {"rsa-sha2-512", "rsa-sha2-256"}
    first = [kind for kind in options.key_types if kind in names]
    options.key_types = first + [kind for kind in options.key_types if kind not in names]


def check_server_key(transport, found, host):
    """Stop unless the server's key is trusted: saved earlier, trusted for this session, or accepted now."""
    key = transport.get_remote_server_key()
    name, kind, printed = known_name(found), key.get_name(), fingerprint(key)
    keys, path = known_hosts(host)
    stored = keys.lookup(name) or {}
    if kind in stored:
        if stored[kind] == key:
            return
        raise RuntimeError(
            f"WARNING: the server key for {name} has CHANGED. It is now {printed}, which is not the key you trusted. "
            "Someone may be intercepting the connection, or the server was reinstalled. Nothing was sent. If you are sure "
            "the change is expected, use Forget server key in Courier, then Test connection to trust the new key.")
    trusted = host.memory.setdefault("trusted", set())
    if (name, kind, key.get_base64()) in trusted:
        return
    if not host.interactive:
        raise RuntimeError(f"{name} is not a trusted server yet. Open Courier and use Test connection to check and trust its key.")
    other = f" You trusted a different kind of key for this server before ({', '.join(sorted(stored))})." if stored else ""
    choice = host.choose(
        "Trust this server?",
        f"This is the first time Courier connects to {name}.{other}\n\nIts {kind} key fingerprint is:\n{printed}\n\n"
        "Compare it with the server's fingerprint (for example from ssh-keygen -lf on the server) before trusting it.",
        ["Trust once", "Trust always"])
    if choice is None:
        raise RuntimeError(f"The key of {name} was not trusted, so nothing was sent.")
    if choice == 1:
        keys.add(name, kind, key)
        path.parent.mkdir(parents=True, exist_ok=True)
        keys.save(str(path))
    else:
        trusted.add((name, kind, key.get_base64()))


def forget_server_key(found, host):
    keys, path = known_hosts(host)
    name = known_name(found)
    removed = name in keys
    if removed:
        del keys[name]
        keys.save(str(path))
    trusted = host.memory.get("trusted", set())
    session = {entry for entry in trusted if entry[0] == name}
    trusted -= session
    return removed or bool(session)


# Signing in --------------------------------------------------------------------------------------------------------

def ask_secret(host, name, title, text):
    """A saved secret, or one typed now when someone can answer."""
    value = host.secret(name)
    if not value and host.interactive:
        value = host.ask(title, text, secret=True)
        if value is None:
            raise Cancelled()
    return value or ""


def load_key(paramiko, found, host):
    path = Path(found["keyFile"]).expanduser()
    if not path.is_file():
        raise RuntimeError(f"The key file {path} does not exist.")
    passphrase = host.secret(secret_name(found, "passphrase")) or None
    try:
        return paramiko.PKey.from_path(path, passphrase.encode() if passphrase else None)
    except (paramiko.PasswordRequiredException, TypeError):
        # paramiko 4 raises TypeError for an encrypted OpenSSH key opened without a passphrase.
        if passphrase:
            raise RuntimeError(f"The saved passphrase does not unlock {path.name}.") from None
        typed = host.ask("Key passphrase", f"Passphrase for {path.name}:", secret=True) if host.interactive else ""
        if typed is None:
            raise Cancelled()
        if not typed:
            raise RuntimeError(f"The key {path.name} needs a passphrase. Save it in Courier.")
        try:
            return paramiko.PKey.from_path(path, typed.encode())
        except (paramiko.SSHException, ValueError, TypeError):
            raise RuntimeError(f"That passphrase does not unlock {path.name}.") from None
    except (paramiko.SSHException, ValueError) as error:
        raise RuntimeError(f"Could not read the key {path.name}: {error}") from error


def interactive_handler(found, host):
    """Answers the server's keyboard-interactive prompts: the saved password for a password prompt, and anything else,
    such as a one-time code, typed by the user."""
    password = host.secret(secret_name(found, "password"))
    used = {"password": False}

    def handler(title, instructions, prompts):
        answers = []
        for text, echo in prompts:
            if "password" in text.lower() and password and not used["password"]:
                used["password"] = True
                answers.append(password)
                continue
            if not host.interactive:
                raise RuntimeError(f"{found['host']} asked for “{text.strip()}”, which needs someone to answer. Uploads "
                                   "from Automation cannot answer prompts such as one-time codes.")
            answer = host.ask(title or "Sign in", "\n".join(part for part in (instructions, text) if part).strip(), secret=not echo)
            if answer is None:
                raise Cancelled()
            answers.append(answer)
        return answers

    return handler


def sign_in(paramiko, transport, found, host):
    user = found["user"]
    remaining = None
    if found["auth"] == "password":
        password = ask_secret(host, secret_name(found, "password"), "Password", f"Password for {user}@{found['host']}:")
        if not password:
            raise RuntimeError("No password is saved. Enter it in Courier and save.")
        remaining = transport.auth_password(user, password)
    elif found["auth"] == "key":
        remaining = transport.auth_publickey(user, load_key(paramiko, found, host))
    elif found["auth"] == "agent":
        agent = paramiko.Agent()
        try:
            keys = agent.get_keys()
            if not keys:
                raise RuntimeError("ssh-agent has no keys. Add one with ssh-add, or choose another way to sign in.")
            for key in keys:
                try:
                    remaining = transport.auth_publickey(user, key)
                    break
                except paramiko.AuthenticationException:
                    continue
            else:
                raise RuntimeError(f"The server accepted none of the {len(keys)} keys in ssh-agent.")
        finally:
            agent.close()
    else:
        remaining = transport.auth_interactive(user, interactive_handler(found, host))
    # A server that also wants a code after a key or password (two-factor) lists what it still needs.
    if remaining and not transport.is_authenticated() and "keyboard-interactive" in remaining:
        transport.auth_interactive(user, interactive_handler(found, host))
    if not transport.is_authenticated():
        raise RuntimeError(f"{found['host']} did not accept the sign-in.")


class Connection:
    """An SFTP session, opened and signed in, closed when the `with` block ends."""

    def __init__(self, options, host):
        self.found = settings(options)
        self.host = host
        self.transport = self.sftp = None

    def __enter__(self):
        if self.transport is not None:
            return self
        paramiko = _paramiko()
        found = self.found
        why = problem(found)
        if why:
            raise RuntimeError(why)
        self.host.report(f"Connecting to {found['host']}…")
        try:
            sock = socket.create_connection((found["host"], found["port"]), timeout=TIMEOUT)
        except OSError as error:
            raise RuntimeError(f"Could not reach {found['host']} on port {found['port']}: {error.strerror or error}") from error
        try:
            self.transport = paramiko.Transport(sock)
            self.transport.banner_timeout = self.transport.auth_timeout = TIMEOUT
            keys, _path = known_hosts(self.host)
            preferred_key_types(self.transport, keys.lookup(known_name(found)))
            self.transport.start_client(timeout=TIMEOUT)
            check_server_key(self.transport, found, self.host)
            sign_in(paramiko, self.transport, found, self.host)
            self.sftp = paramiko.SFTPClient.from_transport(self.transport)
            self.sftp.get_channel().settimeout(TIMEOUT * 3)
        except paramiko.AuthenticationException as error:
            self.close()
            raise RuntimeError(f"{found['host']} did not accept the sign-in for {found['user']}: {error}") from error
        except paramiko.SSHException as error:
            self.close()
            raise RuntimeError(f"SSH error with {found['host']}: {error}") from error
        except BaseException:
            self.close()
            raise
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        if self.sftp is not None:
            self.sftp.close()
        if self.transport is not None:
            self.transport.close()
        self.sftp = self.transport = None

    def root(self):
        """The remote folder, absolute; "" or "~" means the sign-in's home folder."""
        folder = self.found["folder"]
        if folder in ("", "~"):
            return self.sftp.normalize(".")
        if folder.startswith("~/"):
            return posixpath.join(self.sftp.normalize("."), folder[2:])
        return folder if folder.startswith("/") else posixpath.join(self.sftp.normalize("."), folder)


# Uploading ---------------------------------------------------------------------------------------------------------

def exists(sftp, path):
    try:
        sftp.stat(path)
        return True
    except FileNotFoundError:
        return False
    except OSError as error:
        if getattr(error, "errno", None) == 2:
            return False
        raise


def folder_hint(sftp, root):
    """Name the folders inside `root`, since some servers, such as a Synology NAS, only allow writing inside a shared
    folder like /video and not at the top."""
    try:
        names = sorted(entry.filename for entry in sftp.listdir_attr(root)
                       if stat.S_ISDIR(entry.st_mode or 0) and not entry.filename.startswith((".", "#", "@")))
    except OSError:
        return ""
    if not names:
        return ""
    shown = ", ".join(posixpath.join(root, name) for name in names[:6]) + (", …" if len(names) > 6 else "")
    return f" Choose a folder you can write to inside it, such as one of: {shown}"


def make_folders(sftp, folder, made):
    """Create `folder` and any parents missing on the server."""
    if folder in made or folder in ("", "/"):
        return
    try:
        if stat.S_ISDIR(sftp.stat(folder).st_mode):
            made.add(folder)
            return
        raise RuntimeError(f"{folder} on the server is a file, not a folder.")
    except FileNotFoundError:
        pass
    make_folders(sftp, posixpath.dirname(folder), made)
    try:
        sftp.mkdir(folder)
    except OSError:
        # Another transfer may have just made it.
        if not stat.S_ISDIR(sftp.stat(folder).st_mode or 0):
            raise
    made.add(folder)


def remote_path(root, relative):
    parts = [part for part in relative.replace("\\", "/").split("/") if part not in ("", ".")]
    if not parts or ".." in parts:
        raise RuntimeError(f"Unsafe name for the server: {relative}")
    return posixpath.join(root, *parts)


def human_speed(rate):
    for unit in ("B/s", "KB/s", "MB/s", "GB/s"):
        if rate < 1000 or unit == "GB/s":
            return f"{rate:.1f} {unit}" if unit != "B/s" else f"{rate:.0f} {unit}"
        rate /= 1000
    return ""


class Progress:
    """Reports how much of the whole batch is sent, a few times a second."""

    def __init__(self, host, total, verb="Uploading"):
        self.host, self.total, self.done = host, max(total, 1), 0
        self.verb = verb
        self.started = time.monotonic()
        self.last = 0.0

    def update(self, name, sent):
        if self.host.cancelled.is_set():
            raise Cancelled()
        now = time.monotonic()
        if now - self.last < 0.25:
            return
        self.last = now
        moved = self.done + sent
        elapsed = max(now - self.started, 0.001)
        self.host.report(f"{self.verb} {name}", min(moved / self.total, 1.0), human_speed(moved / elapsed))


def send(connection, entry, root, progress, made, replace=""):
    """Upload one file. `replace` is a server path the file may replace even with Overwrite off: the original it was
    downloaded from."""
    sftp, found = connection.sftp, connection.found
    local = Path(entry["path"])
    size = local.stat().st_size
    destination = remote_path(root, entry["relative"])
    make_folders(sftp, posixpath.dirname(destination), made)
    replacing = exists(sftp, destination)
    if replacing and not found["overwrite"] and destination != replace:
        raise RuntimeError(f"{destination} is already on the server. Turn on Replace files already on the server in Courier to replace it.")
    partial = destination + ".part"
    try:
        if exists(sftp, partial):
            sftp.remove(partial)
        sftp.put(str(local), partial, callback=lambda sent, _total: progress.update(local.name, sent), confirm=False)
        written = sftp.stat(partial).st_size
        if written != size:
            raise RuntimeError(f"The server has {written} of {size} bytes of {local.name}.")
        if replacing:
            try:
                sftp.posix_rename(partial, destination)
            except OSError:
                sftp.remove(destination)
                sftp.rename(partial, destination)
        else:
            sftp.rename(partial, destination)
    except BaseException:
        try:
            if connection.transport is not None and connection.transport.is_active():
                sftp.remove(partial)
        except OSError:
            pass
        raise
    progress.done += size
    return destination


def upload(files, options, host):
    if getattr(host, "background", False):
        return queue_uploads(files, options, host)
    found = settings(options)
    uploaded, errors = [], {}
    total = sum(Path(entry["path"]).stat().st_size for entry in files if Path(entry["path"]).is_file())
    progress = Progress(host, total)
    downloads = Downloads(host)
    removing, notes = [], []
    connection = Connection(options, host)
    try:
        connection.__enter__()
    except Cancelled:
        raise RuntimeError("signing in was cancelled") from None
    with connection:  # __enter__ above already signed in; this only closes the connection afterwards.
        root = connection.root()
        made = set()
        for index, entry in enumerate(files):
            if host.cancelled.is_set():
                break
            original = downloads.find(entry.get("source"), found)
            try:
                destination = send(connection, entry, root, progress, made,
                                   original["remote"] if original and found["replaceDownloaded"] else "")
                uploaded.append(entry["path"])
            except Cancelled:
                errors[entry["path"]] = "cancelled"
                break
            except Exception as error:
                errors[entry["path"]] = str(error)
                if connection.transport is None or not connection.transport.is_active():
                    for rest in files[index + 1:]:
                        errors[rest["path"]] = "the connection to the server was lost"
                    break
                continue
            if original is None:
                continue
            if found["replaceDownloaded"] and original["remote"] != destination:
                notes += remove_original(connection.sftp, original)
            if found["removeDownloaded"]:
                removing.append(entry["path"])
            downloads.forget(entry["source"])
    downloads.save()
    text = f"Uploaded {len(uploaded)} of {len(files)} files to {found['host']}"
    host.report(f"{text}. {' '.join(notes)}"[:300] if notes else text, 1.0)
    return {"uploaded": uploaded, "errors": errors,
            "removeLocal": True if found["afterUpload"] == "delete" else (removing or False)}


# Browsing ----------------------------------------------------------------------------------------------------------

def browse_connection(options, host):
    """A signed-in connection kept in host.memory between browse requests, reopened when settings change, the
    server dropped it, or it sat idle."""
    found = settings(options)
    key = connection_key(found)
    kept = host.memory.get("browse")
    if kept is not None:
        connection, kept_key, used = kept
        alive = connection.transport is not None and connection.transport.is_active()
        if kept_key == key and alive and time.monotonic() - used < BROWSE_IDLE:
            connection.host = host
            connection.found = found
            host.memory["browse"] = (connection, key, time.monotonic())
            return connection
        connection.close()
        host.memory.pop("browse", None)
    connection = Connection(options, host).__enter__()
    host.memory["browse"] = (connection, key, time.monotonic())
    return connection


def is_folder(sftp, folder, entry):
    if stat.S_ISLNK(entry.st_mode or 0):
        try:
            return stat.S_ISDIR(sftp.stat(posixpath.join(folder, entry.filename)).st_mode or 0)
        except OSError:
            return False
    return stat.S_ISDIR(entry.st_mode or 0)


def browse(options, host):
    """The folder options["browsePath"] on the server, or the upload folder (the home folder when that doesn't exist
    yet), as {"path", "root", "home", "entries": [{"name", "folder", "size", "modified"}], "more"}. Hidden entries are
    left out unless options["browseHidden"] is true."""
    connection = browse_connection(options, host)
    sftp = connection.sftp
    home = sftp.normalize(".")
    root = connection.root()
    asked = str(options.get("browsePath") or "").strip()
    folder = posixpath.normpath(asked if asked.startswith("/") else posixpath.join(home, asked)) if asked else root
    try:
        listing = sftp.listdir_attr(folder)
    except FileNotFoundError:
        if asked:
            raise RuntimeError(f"{folder} does not exist on the server.")
        folder, listing = home, sftp.listdir_attr(home)
    except PermissionError as error:
        raise RuntimeError(f"You can't open {folder} on the server: permission denied.") from error
    except OSError as error:
        connection.close()
        host.memory.pop("browse", None)
        raise RuntimeError(f"Could not open {folder}: {error}") from error
    hidden = bool(options.get("browseHidden"))
    entries = []
    for entry in listing:
        if not hidden and entry.filename.startswith((".", "#", "@")):
            continue
        entries.append({"name": entry.filename, "folder": is_folder(sftp, folder, entry),
                        "size": entry.st_size or 0, "modified": entry.st_mtime or 0})
    entries.sort(key=lambda item: (not item["folder"], item["name"].casefold()))
    host.memory["browse"] = (connection, host.memory["browse"][1], time.monotonic())
    return json.dumps({"path": folder, "root": root, "home": home, "entries": entries[:BROWSE_LIMIT],
                       "more": max(0, len(entries) - BROWSE_LIMIT)})


def local_hidden(entry):
    if entry.name.startswith("."):
        return True
    attributes = getattr(entry.stat(follow_symlinks=False), "st_file_attributes", 0)
    return bool(attributes & getattr(stat, "FILE_ATTRIBUTE_HIDDEN", 0))


def list_local(options):
    """The folder options["localPath"] on this computer (the home folder when empty or gone), for the window's
    "This computer" side, as {"path", "parent", "home", "entries": [{"name", "path", "folder", "size", "modified"}],
    "more", "error"}. "parent" is "" at the top of a drive. Hidden entries are left out unless options["browseHidden"]."""
    home = os.path.expanduser("~")
    asked = str(options.get("localPath") or "").strip()
    path = os.path.abspath(os.path.expanduser(asked)) if asked else home
    if not os.path.isdir(path):
        path = home
    parent = os.path.dirname(path)
    answer = {"path": path, "parent": "" if parent == path else parent, "home": home, "entries": [], "more": 0, "error": ""}
    hidden = bool(options.get("browseHidden"))
    entries = []
    try:
        with os.scandir(path) as listing:
            for entry in listing:
                try:
                    if not hidden and local_hidden(entry):
                        continue
                    folder = entry.is_dir()
                    info = entry.stat()
                except OSError:
                    continue
                entries.append({"name": entry.name, "path": entry.path, "folder": folder,
                                "size": 0 if folder else info.st_size, "modified": int(info.st_mtime)})
    except PermissionError:
        answer["error"] = f"You can't open {path}: permission denied."
    except OSError as error:
        answer["error"] = f"Could not open {path}: {error.strerror or error}"
    entries.sort(key=lambda item: (not item["folder"], item["name"].casefold()))
    answer["entries"] = entries[:BROWSE_LIMIT]
    answer["more"] = max(0, len(entries) - BROWSE_LIMIT)
    return answer


# Downloading for reprocessing --------------------------------------------------------------------------------------

def server_key(found):
    return f"{found['user']}@{found['host']}:{found['port']}"


def connection_key(found):
    return tuple(found[key] for key in ("profileId", "host", "port", "user", "auth", "keyFile"))


class Downloads:
    """Files downloaded to be reprocessed: each local path and the server file it came from, kept in the plugin's data
    folder so a reupload can replace the original even after MediaFlo restarts."""

    def __init__(self, host):
        self.path = Path(host.data_folder) / "downloads.json"
        try:
            items = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            items = {}
        self.items = items if isinstance(items, dict) else {}
        self.changed = False

    @staticmethod
    def key(path):
        return os.path.normcase(os.path.abspath(str(path)))

    def find(self, source, found):
        item = self.items.get(self.key(source)) if source else None
        return item if (isinstance(item, dict) and item.get("server") == server_key(found)
                        and item.get("profileId", "") == found["profileId"]) else None

    def add(self, local, remote, found):
        self.items[self.key(local)] = {"remote": remote, "server": server_key(found), "profileId": found["profileId"]}
        self.changed = True

    def forget(self, source):
        if self.items.pop(self.key(source), None) is not None:
            self.changed = True

    def save(self):
        if not self.changed:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(json.dumps(self.items, indent=1), encoding="utf-8")
        self.changed = False


def remove_original(sftp, original):
    """Delete the server file a reprocessed upload replaces; notes for the status line when it can't be."""
    try:
        sftp.remove(original["remote"])
    except FileNotFoundError:
        pass
    except OSError as error:
        return [f"Could not remove the original {original['remote']}: {error}."]
    return []


def prune_remote(sftp, folder, root):
    """Remove `folder` and the folders above it that are left empty, up to but not including `root`."""
    root = root.rstrip("/")
    while folder.startswith(root + "/"):
        try:
            if sftp.listdir(folder):
                return
            sftp.rmdir(folder)
        except OSError:
            return
        folder = posixpath.dirname(folder)


def prune_local(folder, root):
    """The same on this computer."""
    try:
        folder, root = Path(folder).resolve(), Path(root).resolve()
    except OSError:
        return
    while folder != root and root in folder.parents:
        try:
            folder.rmdir()
        except OSError:
            return
        folder = folder.parent


def download_list(sftp, remote, base, hidden, found_files):
    """Add (server path, path relative to `base`, size) for the file or folder `remote`, folders with everything
    inside them."""
    info = sftp.stat(remote)
    if not stat.S_ISDIR(info.st_mode or 0):
        found_files.append((remote, posixpath.relpath(remote, base), info.st_size or 0))
        return
    for entry in sorted(sftp.listdir_attr(remote), key=lambda item: item.filename.casefold()):
        if not hidden and entry.filename.startswith((".", "#", "@")) or entry.filename.endswith(".part"):
            continue
        inside = posixpath.join(remote, entry.filename)
        if is_folder(sftp, remote, entry):
            download_list(sftp, inside, base, hidden, found_files)
        else:
            found_files.append((inside, posixpath.relpath(inside, base), entry.st_size or 0))


# Transfers ---------------------------------------------------------------------------------------------------------

CHUNK = 262144
ACTIVE = ("queued", "running")
UNFINISHED = ("queued", "running", "paused", "failed")
# Item fields that only matter while Courier runs; the rest is saved so transfers carry on after a restart.
RUNTIME = ("rate", "stop", "mark")
# Finished, failed and cancelled transfers kept for the window's history, newest last.
HISTORY = 300


class Paused(Exception):
    pass


class Quiet:
    """The host for transfers on Courier's own threads: no one is there to answer questions, and progress shows in the
    Transfers list instead of a MediaFlo progress bar."""
    interactive = False
    background = True

    def __init__(self, host):
        self._host = host
        self.memory = host.memory
        self.cancelled = threading.Event()

    @property
    def data_folder(self):
        return self._host.data_folder

    def report(self, *_args, **_kwargs):
        pass

    def secret(self, name):
        return self._host.secret(name)

    def ask(self, *_args, **_kwargs):
        return None

    def choose(self, *_args, **_kwargs):
        return None

    def activity(self, text, progress=None):
        activity = getattr(self._host, "activity", None)
        if not callable(activity):
            return
        if progress is not None:
            try:
                activity(text, progress)
                return
            except TypeError:
                pass  # MediaFlo before 1.14.2 takes only the text.
        activity(text)


def transfers(host):
    """Courier's one transfer queue, kept in host.memory for as long as MediaFlo runs."""
    with host.memory.setdefault("transfers-lock", threading.Lock()):
        queue = host.memory.get("transfers")
        if queue is None:
            queue = host.memory["transfers"] = Transfers(host)
        return queue


class Transfers:
    """Uploads and downloads sent one or more at a time (the simultaneous setting) over one signed-in connection, each
    worker on its own SFTP channel. Each item can be paused, resumed and cancelled; a paused or interrupted file goes
    on from its .part file. Unfinished items are saved in the data folder and carry on when MediaFlo starts again."""

    def __init__(self, host):
        self.host = Quiet(host)
        self.path = Path(host.data_folder) / "transfers.json"
        self.lock = threading.RLock()
        self.submit = threading.Lock()
        self.talk = threading.Lock()  # for the shared connection's own SFTP channel
        self.options = {}
        self.items = []
        self.finished = []
        self.history = []
        self.workers = 0
        self.connection = None
        self.sign_in = ""
        self.next_id = 1
        self.saved = 0.0
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            data = {}
        if isinstance(data, dict):
            self.options = data.get("options") if isinstance(data.get("options"), dict) else {}
            self.finished = [str(path) for path in data.get("finished") or []]
            self.history = [entry for entry in data.get("history") or [] if isinstance(entry, dict)][-HISTORY:]
            for item in data.get("items") or []:
                if isinstance(item, dict) and item.get("state") in UNFINISHED and item.get("kind") in ("upload", "download"):
                    item["state"] = "queued" if item["state"] == "running" else item["state"]
                    self.items.append(item)
            self.next_id = max([int(item.get("id", 0)) for item in self.items] + [0]) + 1

    # Saving and reporting

    def save(self):
        with self.lock:
            items = [{key: value for key, value in item.items() if key not in RUNTIME}
                     for item in self.items if item["state"] in UNFINISHED]
            data = {"options": self.options, "finished": self.finished, "items": items, "history": self.history}
            self.saved = time.monotonic()
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            temporary = self.path.with_suffix(".tmp")
            temporary.write_text(json.dumps(data, indent=1), encoding="utf-8")
            temporary.replace(self.path)
        except OSError:
            pass

    def changed(self):
        self.save()
        self.show_activity()

    def show_activity(self):
        with self.lock:
            active = [item for item in self.items if item["state"] in ACTIVE]
            progress = None
            if not active:
                text = ""
            else:
                ups = sum(item["kind"] == "upload" for item in active)
                downs = len(active) - ups
                parts = ([f"uploading {ups} file{'s' if ups != 1 else ''}"] if ups else []) + \
                        ([f"downloading {downs} file{'s' if downs != 1 else ''}"] if downs else [])
                size = sum(item.get("size") or 0 for item in active)
                done = sum(min(item.get("done") or 0, item.get("size") or 0) for item in active)
                text = " and ".join(parts)
                text = text[0].upper() + text[1:] + (f" ({int(done * 100 / size)}%)" if size else "")
                rate = sum(item.get("rate") or 0 for item in active if item["state"] == "running")
                if rate:
                    text += f" · {human_speed(rate)}"
                progress = done / size if size else None
        self.host.activity(text, progress)

    def status(self):
        with self.lock:
            items = []
            for item in self.items:
                items.append({"id": item["id"], "kind": item["kind"], "state": item["state"],
                              "name": posixpath.basename(item["remote"]) if item["kind"] == "download" else Path(item["local"]).name,
                              "local": item["local"], "remote": item["remote"], "size": item.get("size") or 0,
                              "done": item.get("done") or 0, "error": item.get("error", ""),
                              "speed": human_speed(item["rate"]) if item["state"] == "running" and item.get("rate") else ""})
            counts = {state: sum(item["state"] == state for item in self.items)
                      for state in ("queued", "running", "paused", "failed", "done", "cancelled")}
            rate = sum(item.get("rate") or 0 for item in self.items if item["state"] == "running")
            return {"items": items, "counts": counts, "speed": human_speed(rate) if rate else "", "signIn": self.sign_in,
                    "finished": list(self.finished), "history": list(self.history), "simultaneous": settings(self.options)["simultaneous"],
                    "profileId": self.options.get("profileId", ""), "submitting": self.submit.locked()}

    def remember(self, item):
        """Add a transfer that ended (done, failed or cancelled) to the history, with the time in milliseconds."""
        with self.lock:
            self.history.append({"time": int(time.time() * 1000), "kind": item["kind"], "state": item["state"],
                                 "name": posixpath.basename(item["remote"]) if item["kind"] == "download" else Path(item["local"]).name,
                                 "local": item["local"], "remote": item["remote"], "size": item.get("size") or 0,
                                 "error": item.get("error", "")})
            del self.history[:-HISTORY]

    # Adding and controlling

    def add(self, kind, local, remote, **extra):
        with self.lock:
            for item in self.items:
                if item["kind"] == kind and item["local"] == local and item["state"] in UNFINISHED:
                    item.update(extra, remote=remote, state="queued", error="")
                    return item
            item = {"id": self.next_id, "kind": kind, "local": local, "remote": remote, "state": "queued", "size": 0,
                    "done": 0, "started": False, "error": "", **extra}
            self.next_id += 1
            self.items.append(item)
            return item

    def control(self, name, ids=None):
        """Pause, resume, cancel or (for finished ones) clear the items with these ids, or all of them; or clear the
        history ("clearHistory")."""
        wanted = None if ids is None else {int(identifier) for identifier in ids}
        cleanup = []
        with self.lock:
            for item in list(self.items):
                if wanted is not None and item["id"] not in wanted:
                    continue
                state = item["state"]
                if name == "pause" and state in ACTIVE:
                    if state == "running":
                        item["stop"] = "pause"
                    else:
                        item["state"] = "paused"
                elif name == "resume" and state in ("paused", "failed"):
                    item.update(state="queued", error="")
                elif name == "resume" and state == "running" and item.get("stop") == "pause":
                    item.pop("stop")
                elif name == "cancel" and state in UNFINISHED:
                    if state == "running":
                        item["stop"] = "cancel"
                    else:
                        item["state"] = "cancelled"
                        self.remember(item)
                        cleanup.append(item)
                elif name == "clear" and state in ("done", "cancelled"):
                    self.items.remove(item)
            if name == "resume":
                self.sign_in = ""
            if name == "clearHistory":
                self.history = []
        for item in cleanup:
            self.discard(item, None)
        self.changed()
        if name == "resume":
            self.start()

    def discard(self, item, sftp):
        """Delete what a cancelled transfer left behind."""
        if item["kind"] == "download":
            partial(Path(item["local"])).unlink(missing_ok=True)
            return
        if sftp is None:
            connection = self.connection
            if not alive(connection):
                return
            with self.talk:
                try:
                    connection.sftp.remove(item["remote"] + ".part")
                except OSError:
                    pass
            return
        try:
            sftp.remove(item["remote"] + ".part")
        except OSError:
            pass

    def taken(self, files):
        with self.lock:
            gone = {str(path) for path in files}
            self.finished = [path for path in self.finished if path not in gone]
        self.save()

    # Connecting

    def connect(self, options, host):
        """The shared connection, signed in now with `host`, who may be able to answer questions."""
        found = settings(options)
        with self.lock:
            current = settings(self.options)
            if self.workers or any(item["state"] in UNFINISHED for item in self.items):
                if (connection_key(found), found["folder"]) != (connection_key(current), current["folder"]):
                    raise RuntimeError("Finish or cancel Courier's current transfers before using another connection.")
                options = self.options
            connection = self.connection
        if alive(connection) and connection_key(connection.found) == connection_key(found) and connection.found["folder"] == found["folder"]:
            with self.lock:
                self.options = dict(options)
            return connection
        if connection is not None:
            connection.close()
        connection = Connection(options, host)
        try:
            connection.__enter__()
        except Cancelled:
            raise RuntimeError("signing in was cancelled") from None
        connection.host = self.host
        with self.lock:
            self.options = dict(options)
            self.connection = connection
            self.sign_in = ""
        return connection

    def channel(self):
        """An SFTP channel of its own for a worker, signing in again without questions when the connection dropped."""
        with self.talk:
            connection = self.connection
            if not alive(connection):
                connection = self.connect(self.options, self.host)
            sftp = connection.transport.open_sftp_client()
            sftp.get_channel().settimeout(TIMEOUT * 3)
            return sftp, connection.root()

    # Working

    def start(self):
        with self.lock:
            wanted = min(settings(self.options)["simultaneous"], sum(item["state"] == "queued" for item in self.items))
            starting = max(0, wanted - self.workers)
            self.workers += starting
        for _ in range(starting):
            threading.Thread(target=self.work, name="Courier transfers", daemon=True).start()
        self.show_activity()

    def next_item(self):
        with self.lock:
            if self.workers > settings(self.options)["simultaneous"]:
                return None
            for item in self.items:
                if item["state"] == "queued":
                    item.update(state="running", error="", rate=0.0, mark=(time.monotonic(), item.get("done") or 0))
                    return item
            return None

    def work(self):
        sftp = root = None
        try:
            while True:
                item = self.next_item()
                if item is None:
                    return
                self.changed()
                try:
                    if sftp is None or sftp.get_channel().closed:
                        sftp, root = self.channel()
                    if item["kind"] == "upload":
                        self.put(sftp, item)
                    else:
                        self.get(sftp, item)
                    item["state"] = "done"
                except Paused:
                    item["state"] = "paused"
                except Cancelled:
                    self.discard(item, sftp)
                    item["state"] = "cancelled"
                except Exception as error:
                    message = str(error) or type(error).__name__
                    item.update(state="failed", error=message)
                    if sftp is None:
                        self.fail_all(message)
                        return
                    if sftp.get_channel().closed or not alive(self.connection):
                        sftp = None
                finally:
                    item.pop("stop", None)
                    item["rate"] = 0.0
                if item["state"] != "paused":
                    self.remember(item)
                self.changed()
        finally:
            if sftp is not None:
                sftp.close()
            with self.lock:
                self.workers -= 1
                idle = self.workers == 0
            if idle:
                self.settle()

    def fail_all(self, message):
        """Signing in without anyone to answer failed: stop until someone signs in from Courier's window."""
        with self.lock:
            for item in self.items:
                if item["state"] == "queued":
                    item.update(state="failed", error=message)
                    self.remember(item)
            self.sign_in = message

    def settle(self):
        """With nothing left to send, close the connection and start any work added meanwhile."""
        with self.lock:
            pending = any(item["state"] == "queued" for item in self.items)
            connection = None if pending else self.connection
            if not pending:
                self.connection = None
        if connection is not None:
            with self.talk:
                connection.close()
        self.changed()
        if pending:
            self.start()

    def moved(self, item, count):
        item["done"] = (item.get("done") or 0) + count
        stop = item.get("stop")
        if stop == "pause":
            raise Paused()
        if stop == "cancel":
            raise Cancelled()
        now = time.monotonic()
        started, done = item.get("mark") or (now, 0)
        if now - started >= 1.0:
            item["rate"] = (item["done"] - done) / (now - started)
            item["mark"] = (now, item["done"])
            self.show_activity()
            if now - self.saved >= 5:
                self.save()

    def put(self, sftp, item):
        found = settings(self.options)
        local = Path(item["local"])
        if not local.is_file():
            raise RuntimeError(f"{local} is no longer on this computer.")
        size = item["size"] = local.stat().st_size
        destination = item["remote"]
        make_folders(sftp, posixpath.dirname(destination), set())
        replacing = exists(sftp, destination)
        if replacing and not found["overwrite"] and destination != item.get("replace"):
            raise RuntimeError(f"{destination} is already on the server. Turn on Replace files already on the server in Courier to replace it.")
        part = destination + ".part"
        offset = 0
        if item.get("started"):
            try:
                offset = sftp.stat(part).st_size or 0
            except OSError:
                offset = 0
        offset = offset if offset <= size else 0
        item.update(started=True, done=offset, mark=(time.monotonic(), offset))
        with local.open("rb") as source, sftp.open(part, "r+b" if offset else "wb") as target:
            target.set_pipelined(True)
            source.seek(offset)
            target.seek(offset)
            while chunk := source.read(CHUNK):
                target.write(chunk)
                self.moved(item, len(chunk))
        written = sftp.stat(part).st_size
        if written != size:
            sftp.remove(part)
            item["started"] = False
            raise RuntimeError(f"The server had {written} of {size} bytes; Resume sends it again.")
        if replacing:
            try:
                sftp.posix_rename(part, destination)
            except OSError:
                sftp.remove(destination)
                sftp.rename(part, destination)
        else:
            sftp.rename(part, destination)
        self.uploaded(sftp, item, found)

    def uploaded(self, sftp, item, found):
        original = item.get("replace") or ""
        if original and found["replaceDownloaded"] and original != item["remote"]:
            notes = remove_original(sftp, {"remote": original})
            if notes:
                item["error"] = notes[0]
            elif item.get("remoteRoot"):
                prune_remote(sftp, posixpath.dirname(original), item["remoteRoot"])
        if item.get("source"):
            with self.lock:
                downloads = Downloads(self.host)
                downloads.forget(item["source"])
                downloads.save()
        if item.get("removeAfter"):
            Path(item["local"]).unlink(missing_ok=True)
            if item.get("root"):
                prune_local(Path(item["local"]).parent, item["root"])

    def get(self, sftp, item):
        local = Path(item["local"])
        size = item["size"] = sftp.stat(item["remote"]).st_size or 0
        # With Replace off, a file already here is kept: one the same size counts as downloaded already.
        if local.exists() and not (item.get("overwrite") and local.is_file()):
            if local.is_file() and local.stat().st_size == size:
                item["done"] = size
                self.downloaded(item)
                return
            raise RuntimeError(f"{local} is already on this computer. Turn on Replace files already on this computer "
                               "in Courier to replace it.")
        part = partial(local)
        offset = part.stat().st_size if item.get("started") and part.is_file() else 0
        offset = offset if offset <= size else 0
        item.update(started=True, done=offset, mark=(time.monotonic(), offset))
        local.parent.mkdir(parents=True, exist_ok=True)
        with sftp.open(item["remote"], "rb") as source, part.open("r+b" if offset else "wb") as target:
            source.seek(offset)
            target.seek(offset)
            target.truncate()
            source.prefetch(size)
            while chunk := source.read(CHUNK):
                target.write(chunk)
                self.moved(item, len(chunk))
        if part.stat().st_size != size:
            part.unlink(missing_ok=True)
            item["started"] = False
            raise RuntimeError(f"Only {part.stat().st_size if part.exists() else 0} of {size} bytes arrived; Resume "
                               "fetches it again.")
        part.replace(local)
        self.downloaded(item)

    def downloaded(self, item):
        with self.lock:
            downloads = Downloads(self.host)
            downloads.add(item["local"], item["remote"], settings(self.options))
            downloads.save()
            self.finished.append(item["local"])


def alive(connection):
    return connection is not None and connection.transport is not None and connection.transport.is_active()


def partial(local):
    return local.with_name(local.name + ".part")


def queue_uploads(files, options, host):
    """Hand the files to the transfer queue, signed in first while someone may be there to answer, and return at once:
    MediaFlo carries on while Courier sends them."""
    queue = transfers(host)
    with queue.submit:
        return add_uploads(queue, files, options, host)


def add_uploads(queue, files, options, host):
    found = settings(options)
    connection = queue.connect(options, host)
    with queue.talk:
        root = connection.root()
    downloads = Downloads(host)
    queued, errors = [], {}
    for entry in files:
        try:
            destination = remote_path(root, entry["relative"])
        except RuntimeError as error:
            errors[entry["path"]] = str(error)
            continue
        original = downloads.find(entry.get("source"), found)
        reprocessed = original is not None
        queue.add("upload", entry["path"], destination,
                  replace=original["remote"] if reprocessed and found["replaceDownloaded"] else "",
                  source=entry.get("source", "") if reprocessed else "", remoteRoot=root,
                  root=entry.get("root", ""),
                  removeAfter=bool(found["afterUpload"] == "delete" or entry.get("staged")
                                   or (reprocessed and found["removeDownloaded"])))
        queued.append(entry["path"])
    queue.changed()
    queue.start()
    host.report(f"Courier is sending {len(queued)} file{'s' if len(queued) != 1 else ''} to {found['host']}", 1.0)
    return {"uploaded": [], "queued": queued, "errors": errors, "removeLocal": False}


def download(options, host):
    """Queue options["downloadPaths"] (server files and folders) to download into options["downloadFolder"], as JSON
    {"queued": count, "folder", "errors": {server path: error}}. Files under the upload folder keep their folders
    relative to it, so MediaFlo sees the same collection; others keep the folder chosen and what is inside it. Each file
    is remembered, so uploading it again can replace the original on the server."""
    queue = transfers(host)
    with queue.submit:
        return add_downloads(queue, options, host)


def add_downloads(queue, options, host):
    paths, folder = download_request(options)
    found = settings(options)
    host.report("Finding the files to download…", 0.0)
    wanted, errors = wanted_files(queue, paths, options, host)
    for remote, relative, size in wanted:
        try:
            local = folder.joinpath(*Path(remote_path("/", relative)).parts[1:])
        except RuntimeError as error:
            errors[remote] = str(error)
            continue
        queue.add("download", str(local), remote, size=size, overwrite=found["overwriteDownloads"])
    queue.changed()
    queue.start()
    text = f"Downloading {len(wanted)} file{'s' if len(wanted) != 1 else ''} to {folder}"
    host.report(text, 1.0)
    return json.dumps({"queued": len(wanted), "folder": str(folder), "errors": errors})


def dropped_path(item):
    """A path on this computer from a dropped file:// link or a path; "" for anything else, such as a web link."""
    text = str(item or "").strip()
    if text.lower().startswith("file:"):
        parsed = urlparse(text)
        path = url2pathname(parsed.path)
        if parsed.netloc and parsed.netloc.lower() != "localhost":
            path = "//" + parsed.netloc + path
        text = path
    elif "://" in text:
        return ""
    return text if text and os.path.isabs(text) else ""


def dropped_files(items):
    """(local file, name it keeps on the server) for each dropped file, and every file inside dropped folders, which
    keep the folder's name and layout; with {item: error} for what is not on this computer."""
    files, errors, seen = [], {}, set()
    for item in items or []:
        path = dropped_path(item)
        local = Path(path) if path else None
        if local is None or not local.exists():
            errors[str(item)] = "This is not a file or folder on this computer."
            continue
        if local.is_file():
            found = [(local, local.name)]
        else:
            found = []
            for folder, names, filenames in os.walk(local):
                names.sort()
                for name in sorted(filenames):
                    inside = Path(folder) / name
                    if inside.is_file() and not name.endswith(".part"):
                        found.append((inside, posixpath.join(local.name, *inside.relative_to(local).parts)))
        for inside, relative in found:
            if str(inside) not in seen:
                seen.add(str(inside))
                files.append((str(inside), relative))
    return files, errors


def upload_dropped(options, host):
    """Queue options["uploadPaths"], files and folders dropped on Courier's window, to upload into the server folder
    options["uploadFolder"] (the upload folder when blank), as JSON {"queued": count, "folder", "errors"}. The files
    on this computer are always kept, whatever Courier does after MediaFlo's uploads."""
    queue = transfers(host)
    with queue.submit:
        return add_dropped(queue, options, host)


def add_dropped(queue, options, host):
    files, errors = dropped_files(options.get("uploadPaths"))
    if not files:
        raise RuntimeError(next(iter(errors.values()), "Drop files or folders from this computer to upload them."))
    connection = queue.connect(options, host)
    with queue.talk:
        root = connection.root()
    wanted = str(options.get("uploadFolder") or "").strip()
    folder = posixpath.normpath(wanted) if wanted.startswith("/") else root
    queued = 0
    for local, relative in files:
        try:
            destination = remote_path(folder, relative)
        except RuntimeError as error:
            errors[local] = str(error)
            continue
        queue.add("upload", local, destination, remoteRoot=root)
        queued += 1
    queue.changed()
    queue.start()
    return json.dumps({"queued": queued, "folder": folder, "errors": errors})


def download_request(options):
    """The server paths and local folder a download or its summary is for."""
    paths = [posixpath.normpath(str(path)) for path in options.get("downloadPaths") or [] if str(path).strip()]
    folder = Path(str(options.get("downloadFolder") or "")).expanduser()
    if not paths:
        raise RuntimeError("Choose files or folders to download first.")
    if not str(options.get("downloadFolder") or "").strip() or not folder.is_dir():
        raise RuntimeError("Choose a folder on this computer to download to.")
    return paths, folder


def wanted_files(queue, paths, options, host):
    """Every file under `paths` on the server, as (server path, path relative to where it lands, size), and the
    paths that could not be opened."""
    connection = queue.connect(options, host)
    with queue.talk:
        return list_downloads(connection, paths, options)


def list_downloads(connection, paths, options):
    wanted, errors = [], {}
    root = connection.root()
    for remote in paths:
        base = root if remote.startswith(root.rstrip("/") + "/") else posixpath.dirname(remote)
        try:
            download_list(connection.sftp, remote, base, bool(options.get("browseHidden")), wanted)
        except OSError as error:
            errors[remote] = f"Could not open it: {error}"
    return wanted, errors


def measure(options, host):
    """What downloading options["downloadPaths"] would bring, before anything is queued, as JSON {"files", "bytes",
    "picked", "folder", "free", "errors"}: folders are counted with everything inside them, and "free" is the space
    left where the files go, or -1 when it can't be read."""
    paths, folder = download_request(options)
    host.report("Counting the files to download…", 0.0)
    wanted, errors = list_downloads(browse_connection(options, host), paths, options)
    try:
        free = shutil.disk_usage(folder).free
    except OSError:
        free = -1
    host.report("Counted the files to download.", 1.0)
    return json.dumps({"files": len(wanted), "bytes": sum(size for _, _, size in wanted), "picked": len(paths),
                       "folder": str(folder), "free": free, "errors": errors})


def resume(_options, host):
    """Resume using the queue's saved connection, not MediaFlo's current menu choice."""
    queue = transfers(host)
    queue.start()


def query(name, options, host):
    """Quick questions from Courier's window: "status" as JSON; "pause", "resume", "cancel" and "clear" for
    options["ids"] or, without it, every transfer; "clearHistory"; "taken" when MediaFlo has the downloaded
    options["files"]; "local" lists a folder on this computer (see list_local)."""
    if name == "local":
        return json.dumps(list_local(options))
    queue = transfers(host)
    if name in ("pause", "resume", "cancel", "clear", "clearHistory"):
        ids = options.get("ids")
        # A submission can be waiting for a sign-in prompt on the UI thread.
        if not queue.submit.acquire(blocking=False):
            raise RuntimeError("Wait for Courier to finish setting up the transfer and try again.")
        try:
            queue.control(name, None if ids is None else list(ids))
        finally:
            queue.submit.release()
    elif name == "taken":
        queue.taken(options.get("files") or [])
    elif name == "simultaneous":
        with queue.lock:
            if connection_key(settings(options)) == connection_key(settings(queue.options)):
                queue.options["simultaneous"] = simultaneous(options.get("simultaneous"))
        queue.start()
    elif name != "status":
        raise RuntimeError(f"Unknown query: {name}")
    return json.dumps(queue.status())


def action(name, options, host):
    found = settings(options)
    if name in ("download", "measure", "upload"):
        try:
            return {"download": download, "measure": measure, "upload": upload_dropped}[name](options, host)
        except Cancelled:
            raise RuntimeError("Cancelled.")
    if name == "signin":
        queue = transfers(host)
        try:
            with queue.submit:
                queue.connect(options, host)
                queue.control("resume", [item["id"] for item in queue.items if item["state"] == "failed"])
        except Cancelled:
            raise RuntimeError("Cancelled.")
        return f"Signed in to {found['host']}. The transfers carry on."
    if name == "browse":
        try:
            return browse(options, host)
        except Cancelled:
            raise RuntimeError("Cancelled.")
    if name == "forget":
        if problem(found) and not found["host"]:
            raise RuntimeError("Enter the server's address first.")
        if forget_server_key(found, host):
            return f"Forgot the key of {known_name(found)}. The next connection asks you to trust it again."
        return f"No key was saved for {known_name(found)}."
    if name != "test":
        raise RuntimeError(f"Unknown action: {name}")
    try:
        with Connection(options, host) as connection:
            root = connection.root()
            try:
                info = connection.sftp.stat(root)
            except FileNotFoundError:
                return f"Signed in to {found['host']} as {found['user']}. {root} does not exist yet; it is created with the first upload."
            if not stat.S_ISDIR(info.st_mode):
                raise RuntimeError(f"Signed in, but {root} on the server is a file, not a folder.")
            probe = posixpath.join(root, f".courier-test-{int(time.time())}.part")
            try:
                with connection.sftp.open(probe, "wb") as handle:
                    handle.write(b"courier")
                connection.sftp.remove(probe)
            except OSError as error:
                raise RuntimeError(f"Signed in, but cannot write to {root}: {error}.{folder_hint(connection.sftp, root)}") from error
            return f"Connected to {found['host']} as {found['user']}. {root} is ready for uploads."
    except Cancelled:
        raise RuntimeError("Cancelled.")
