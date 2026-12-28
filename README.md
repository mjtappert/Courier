# Courier

**Sorted here. Delivered there.**

> **Release candidate.** Courier is nearly done and being checked before it's called stable. Keep a copy of anything important until you trust it with your files.
> Its window shows an orange **RC** badge (MediaFlo's plugin list still says **BETA** for now), and a **REMOTE** badge: it works with MediaFlo Remote.
>
> Courier is provided on a best-effort basis, with no warranty. The authors accept zero liability for lost, damaged,
> overwritten, or incomplete files, or any other loss from using it. The **ⓘ** button in Courier's header shows this
> notice.

![Courier's transfer queue](docs/screenshots/transfers-light.png)

Courier is a [MediaFlo](https://github.com/mjtappert/MediaFlo) plugin that uploads the files MediaFlo applies to a
server over **SFTP**: renamed videos, their subtitles, artwork, and NFO files, in the same folders MediaFlo gives them.

It needs **MediaFlo 1.14.5 or later**, which includes the SFTP library Courier uses (paramiko) and the shared
plugin controls Courier is drawn with.

Courier's window is the size of MediaFlo's other plugin windows, and French shows when MediaFlo is set to French
(MediaFlo 1.19.4 or later, which also gives file sizes in the units chosen in MediaFlo's Settings).

Courier's buttons follow MediaFlo's **Button labels** setting (Settings → General → Appearance, MediaFlo 1.15.5 or
later): icons with labels, icons only with each name in a tooltip, or adaptive, which drops the labels in a narrow
window.

## Install

In MediaFlo, open **Settings → Plugins → Install a plugin** and enter `mjtappert/Courier`, or install the `.zip` from
the latest [release](https://github.com/mjtappert/Courier/releases).

## Set up

1. Open **Courier** from MediaFlo's main window. With no server set up yet, it opens on its settings; once one is,
   it opens on the server browser, or on **Transfers** if that was showing last. The gear at the top right opens
   the settings at any time, and **Back to the server** (or **Back to the transfers**) at the top of them closes them.
2. Enter the server address, port, user name, and the folder to upload into.
3. Choose how to sign in:
   - **Password**: saved in the system keyring, never in MediaFlo's settings.
   - **SSH key file**: with an optional passphrase, also kept in the keyring.
   - **Keys in ssh-agent**.
   - **Password and one-time code**: Courier asks for the code each time.
4. Click **Test connection**. The first time, Courier shows the server's key fingerprint and asks whether to trust it
   once or always. Compare it with the server's (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`).
5. In MediaFlo's main window, click the target beside **Move to** (it becomes **Upload to**) and pick the SFTP server.
   The target shows a purple **SFTP** badge, so it is always clear files are leaving this computer.

In MediaFlo 1.14.0 or later, use **Connections** in Courier to save, edit, or remove named
SFTP connections. Your existing connection and keyring credentials are kept. Turn on **Show in MediaFlo's Move to
menu** and save each connection you want to offer. That choice applies to both Apply and
Automation; if you hide or remove that connection, choose another destination before uploading. Passwords and
passphrases are kept separately in the system keyring and removed when you remove their connection. Older MediaFlo
versions support only the original single-connection setup.

To look through a server, open Courier, click **Browse** beside the folder in its settings, or click **Courier ▾** in
MediaFlo's header and pick **Browse servers**, whatever **Move to** is set to. Courier opens the connection that is the upload target, or else the
one you browsed last. With more than one connection, pick another from the list at the top left of the browser. Click a
folder to open it, use the path above the list to go back, and click **Upload here** to send uploads to the folder you
are in.

Click **This computer** to show your own files beside the server's, like a two-pane FTP program. Tick files on either
side, then click **Upload** to send the ticked local files to the server folder you are in, or **Download here** (also
in a server item's menu as **Download to This computer**) to bring the ticked server files into the local folder you
are in. You can also drag files from one side to the other: drop them on a folder to send them into it, or anywhere
else in the other side to send them to the folder shown. Ticked files travel together. Each side has its own **Up**
and home buttons above its list. Drag the divider to resize the two sides. Courier remembers whether the split is open, the local folder and
the divider position. On a narrow window the two sides stack; with MediaFlo 1.14.5 or later, Courier widens the window
when you open the split and puts it back when you close it.

![Browsing a server beside This computer](docs/screenshots/browse-split-light.png)

## Open Courier as an app

In MediaFlo 1.14.2 or later, Courier can be used on its own, like any other app. The first time you open it, MediaFlo
offers to **Add Courier as an app**; you can also click **Add as app** beside Courier in MediaFlo's **Settings →
Plugins**, or turn on **Courier in the app launcher** under **Open as an app** in Courier's settings. Courier then
appears in your app menu (Linux) or Start menu (Windows) with its own icon. Opening it from there shows only Courier's
window, with MediaFlo waiting in the system tray, and closing it leaves MediaFlo running so transfers carry on.

On Windows, with MediaFlo 1.14.3 or later, Courier's window has its own taskbar button with Courier's icon, instead of
being stacked under MediaFlo's. Pin it to open Courier straight from the taskbar. If an older pin opens a second
button, unpin it and pin Courier again from the Start menu. You can also open Courier from a terminal with
`mediaflo --plugin courier`. Courier as an app is not available on macOS yet.

While files are moving, MediaFlo's status line and Courier's taskbar button show Courier's progress and transfer speed.

## Download from the server

![Downloading two seasons, with the size summary](docs/screenshots/download-light.png)

While browsing, tick files or folders and click **Download**. Before anything is sent, Courier adds up what you
picked, counting every file inside folders, and shows the number of files, their total size, where they go, and how
much space is free there. It warns in orange when there isn't enough room or some items can't be read. Click
**Download** again to start, or **Cancel**.

Double-click a file to download just that file. Right-click a file or folder for **Download**, **Download to…** (a
folder of your choosing, for these files only), **Select**, and **Send uploads to this folder**. While browsing,
**Backspace** or **Alt+Up** goes up a folder, **F5** refreshes, **Ctrl+A** selects everything, **Ctrl+D** or
**Enter** downloads what is selected, and **Ctrl+,** returns to the settings.

## Upload by dropping files

Drag files or folders from your file manager onto Courier's window to upload them. While browsing they go to the
folder shown; otherwise to the upload folder. Folders keep their name and the folders inside them. Files dropped this
way are always kept on this computer, whatever Courier does with MediaFlo's uploads, and an existing file on the server
is only replaced when **Replace files already on the server** is on.

Downloads go to MediaFlo's default folder. When that is the folder Automation watches, they are matched, renamed, and
uploaded again by themselves; otherwise they are added to MediaFlo's file list once they arrive. Under **Transfers**
in Courier's settings you can have a re-uploaded file **Replace the original on the server**, and then **delete the
copy on this computer**.

On a Synology NAS, turn on SFTP in **Control Panel → File Services → FTP → SFTP**. Its top folder `/` only lists the
shared folders and cannot be written to, so upload into a shared folder such as `/video` or `/homes/<user>`. If a folder
cannot be written to, **Test connection** names the folders inside it.

Apply now writes the files and then uploads them. With no save location set in MediaFlo, files are written to a
staging folder first and removed once uploaded.

## Upload files other plugins send

Turn on **Upload files other plugins send** in Courier's settings, under **Uploads**, and files another plugin sends
are uploaded to the upload folder as soon as Courier is free, like files dropped on its window, and kept on this
computer. Off by default. MediaFlo keeps plugins from sending each other files until you allow it; turning this on asks first. Needs MediaFlo 1.15.0 or later.

## Transfers

Uploads and downloads run in the background, so MediaFlo carries on while they are sent. Open the queue with
**Transfers** in Courier's window or **Courier ▾ → Transfers** in MediaFlo's header, and follow overall progress in
MediaFlo's status bar.

- **Files at a time** sends one to five files at once over one signed-in connection.
- Finish or cancel that connection's transfers before queuing work on a different connection. Changing the
  upload target never retargets files already in the queue.
- Each file can be paused, resumed, or cancelled, or all of them with **Pause all**, **Resume all**, and
  **Cancel all**. **Clear finished** tidies the list.
- A paused or interrupted file carries on where it stopped, even after MediaFlo restarts.
- **History** lists transfers that finished, failed, or were cancelled, grouped by day like MediaFlo's Automation
  history, and **Clear history** empties it. MediaFlo shows a short message when a batch of transfers ends. Both need
  MediaFlo 1.14.5 or later.
- If Courier can't sign in on its own (for example, it needs a one-time code), the queue shows a **Sign in** button.
- Right-click a transfer, or select it and press the **Menu** key, to pause, resume, retry, or cancel it, show its
  file on this computer, or open its folder on the server. **Space** pauses or resumes the selected transfer, **Delete**
  cancels it, and **F5** refreshes the list.

## Control from another computer

With MediaFlo 1.17.0 or later, **MediaFlo Remote** on another of your computers, or on your phone or tablet, shows
Courier's transfers with their progress, and can send files or a folder from this computer, resume or retry, remove,
pause, or cancel transfers, clear finished ones, and change the connection, upload folder, **Files at a time**,
**Replace files already on the server**, and **After uploading**. With MediaFlo 1.17.5 or later, **Browse…** beside
the upload folder lists the server's folders to choose it from, without changing what Courier's window here shows.
Only connection names and the server's folder names are shared, never server addresses, user names, passwords, or
keys. Older MediaFlo versions are unaffected.

## How it uploads

- Each file is sent as `name.part`, checked for size, then renamed, so the server never shows half a file.
- Files already on the server are kept unless **Replace files already on the server** is on.
- When downloading, a file already on this computer is kept (one the same size counts as downloaded) unless
  **Replace files when downloading** is on. The new copy arrives as `name.part` and only
  replaces the old file once complete.
- **After uploading** can keep the local files or delete them. They are deleted only when every file of that change
  uploaded.
- Undo in MediaFlo changes only files on this computer. Uploaded copies stay on the server.
- If a server's key changes, Courier stops and sends nothing until you use **Forget server key** (under **Server** in the settings) and trust the new one.
- Automation uploads unattended: the server must already be trusted and the password saved, and it cannot answer
  one-time codes.
- Local files deleted after a background upload finishes aren't in MediaFlo's undo history.

Courier turns on MediaFlo's **Keep MediaFlo running in the system tray** once when installed, and MediaFlo asks before
quitting while Courier is working.

![Courier's settings](docs/screenshots/settings-light.png)

## Develop

```sh
python -m venv --system-site-packages .venv && .venv/bin/pip install paramiko
.venv/bin/python -m unittest discover -s tests
```

The tests run a real SFTP server on this computer. To try a local copy, point **Settings → Plugins → Plugin folder**
at this folder.

## License

MIT
