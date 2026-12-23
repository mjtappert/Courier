"""Courier: upload the files MediaFlo applies to a server over SFTP.

MediaFlo loads this file as the plugin's upload adapter and calls, on a worker thread:

- target(options): where files go, for the window to show; fast and offline.
- upload(files, options, host): send the files; returns what was uploaded and what failed.
- action(name, options, host): "test" signs in and checks the remote folder; "forget" drops the saved server key;
  "browse" lists the folder options["browsePath"] (the upload folder when empty) as JSON for the window's browser.

`options` are the settings saved in Courier's window. Passwords and passphrases are never in `options`; they live in
the system keyring and are read with host.secret().
"""

import base64
import hashlib
import json
import posixpath
import socket
import stat
import time
from pathlib import Path

TIMEOUT = 20
DEFAULT_PORT = 22
# A browsing session stays open between clicks for this long, in seconds, so each folder opens quickly.
BROWSE_IDLE = 300
BROWSE_LIMIT = 2000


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
        "port": port,
        "user": str(options.get("user") or "").strip(),
        "auth": str(options.get("auth") or "password"),
        "keyFile": str(options.get("keyFile") or "").strip(),
        "folder": folder.rstrip("/") or ("/" if folder.startswith("/") else ""),
        "overwrite": bool(options.get("overwrite")),
        "afterUpload": "delete" if options.get("afterUpload") == "delete" else "keep",
    }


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
    return {"kind": "SFTP", "label": address(found), "ready": True}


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
    passphrase = host.secret("passphrase") or None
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
    password = host.secret("password")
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
        password = ask_secret(host, "password", "Password", f"Password for {user}@{found['host']}:")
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
    sftp.mkdir(folder)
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
    """Reports how much of the whole batch is uploaded, a few times a second."""

    def __init__(self, host, total):
        self.host, self.total, self.done = host, max(total, 1), 0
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
        self.host.report(f"Uploading {name}", min(moved / self.total, 1.0), human_speed(moved / elapsed))


def send(connection, entry, root, progress, made):
    sftp, found = connection.sftp, connection.found
    local = Path(entry["path"])
    size = local.stat().st_size
    destination = remote_path(root, entry["relative"])
    make_folders(sftp, posixpath.dirname(destination), made)
    replacing = exists(sftp, destination)
    if replacing and not found["overwrite"]:
        raise RuntimeError(f"{destination} is already on the server. Turn on Overwrite in Courier to replace it.")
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


def upload(files, options, host):
    found = settings(options)
    uploaded, errors = [], {}
    total = sum(Path(entry["path"]).stat().st_size for entry in files if Path(entry["path"]).is_file())
    progress = Progress(host, total)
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
            try:
                send(connection, entry, root, progress, made)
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
    host.report(f"Uploaded {len(uploaded)} of {len(files)} files to {found['host']}", 1.0)
    return {"uploaded": uploaded, "errors": errors, "removeLocal": found["afterUpload"] == "delete"}


# Browsing ----------------------------------------------------------------------------------------------------------

def browse_connection(options, host):
    """A signed-in connection kept in host.memory between browse requests, reopened when settings change, the
    server dropped it, or it sat idle."""
    found = settings(options)
    key = (found["host"], found["port"], found["user"], found["auth"], found["keyFile"])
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


def action(name, options, host):
    found = settings(options)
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
