<p align="center">
  <img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" height="128" alt="MeiConnect icon">
</p>

<h1 align="center">MeiConnect</h1>

<p align="center">A connection manager for macOS: SSH, Remote Desktop, tunnels and AWS Session Manager connections in one tree, with every session in a tab.</p>

<p align="center">
  <a href="https://github.com/stickpin/MeiConnect/releases/latest"><img src="https://img.shields.io/github/v/release/stickpin/MeiConnect" alt="Version"></a>
  <a href="https://github.com/stickpin/MeiConnect/releases"><img src="https://img.shields.io/github/downloads/stickpin/MeiConnect/total" alt="Downloads"></a>
</p>

<p align="center">
  <img src="docs/screenshots/main.png" width="760" alt="MeiConnect with the connection tree and an SSH session">
</p>

- [Requirements](#requirements)
- [Install and update](#install-and-update)
- [Connection files](#connection-files)
- [Import from Royal TSX](#import-from-royal-tsx)
- [Folders and inherited settings](#folders-and-inherited-settings)
- [Credentials](#credentials)
- [SSH](#ssh)
- [Files (SFTP)](#files-sftp)
- [Tunnels](#tunnels)
- [Remote Desktop](#remote-desktop)
- [Navigation panel and full screen](#navigation-panel-and-full-screen)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Settings](#settings)
- [Not done yet](#not-done-yet)
- [Building from source](#building-from-source)
- [Licenses](#licenses)

## Requirements

- macOS 14 (Sonoma) or later, on Apple silicon or Intel

Nothing else has to be installed. SSH uses the `ssh` that comes with macOS. For AWS Session Manager
(SSM), Amazon's plugin is inside the app, for both kinds of Mac, and the AWS CLI is not needed. The only
exception are hosts in your own `~/.ssh/config` whose `ProxyCommand` runs `aws`: `ssh` starts that itself.

## Install and update

Unzip `MeiConnect-<version>.zip` and move `MeiConnect.app` to the Applications folder.

The app is not notarized by Apple. If macOS refuses to open a copy that you downloaded with a
browser, remove the download mark once:

```sh
xattr -dr com.apple.quarantine /Applications/MeiConnect.app
```

**Updates:** MeiConnect looks for a new version once a day, and any time with
MeiConnect > Check for Updates…. It shows what is new and asks before it installs anything. An
update is only accepted with a valid signature. The daily check can be turned off in
Settings > General.

After an update, macOS may ask again whether MeiConnect may use its passwords in the Keychain, once
for each password. That happens because the app has no Apple developer signature, so every version is a
new app to the Keychain. With [Keep passwords in this file](#connection-files) it no longer asks.

**From 1.0 to 1.1:** connections over AWS SSM need an [AWS access key](#credentials) once, because the
profiles in `~/.aws` are no longer used.

## Connection files

Connections live in documents with the extension `.meiconnect`. Several can be open at once, and
they open again at the next start.

- **Location:** File > Save As… moves on to a new file wherever you want. The old file stays where it was.
- **Saving:** every change is saved at once, or only with ⌘S when File > Auto-save is off. Then
  MeiConnect asks about unsaved changes before a document closes or the app quits. If something
  else changed the file in the meantime, it asks before it overwrites it.
- **Encryption:** File > Password Protection… encrypts the whole file with AES-256. Nobody can
  recover a forgotten password.
- **Keep passwords in this file:** a switch in the same window. Your passwords and AWS keys then move from
  the Keychain into the encrypted file, so the file works on another Mac without typing them again.
  Whoever has the file and its password has all of them. Turning the switch off, or removing the
  file's password, moves them back to the Keychain. When you turn it on, macOS asks once for each stored password: choose
  Always Allow until it stops. Nothing changes before all of them are read. Earlier versions of MeiConnect can't open such a file.
- **Touch ID:** can unlock an encrypted file on the Mac where you turned it on. The password always works too.
- **Lock Document** closes an encrypted document until it is unlocked again.

The format is described in [docs/document-format.md](docs/document-format.md).

## Import from Royal TSX

**File > Import from Royal TSX…** reads a `.rtsz` document without changing it. It shows
what it found before anything is imported, and puts it into a new document or into a new folder of
an open one.

- Imported: folders, SSH connections with their tunnels, Remote Desktop connections with clipboard
  and shared folders, SFTP connections, credentials with user name and key file, descriptions and
  plain-text notes. Connections that run `ssh <name>` become SSH connections to that name, so
  `~/.ssh/config` still applies.
- Saved credentials stay credentials. A user name or key that belongs to one connection goes into
  that connection.
- Passwords are encrypted in the document and can't be read. Type them in the connection or under
  Credentials. Until then you are asked when you connect.
- Not imported: serial, Telnet, FTP, TeamViewer and other kinds of connections, other commands,
  gateways, extra SSH options, and the document's trash. The summary names what is left out.
- A document that is encrypted with a password has to be saved without one first.

## Folders and inherited settings

Folders can hold connections and other folders. Login, port, transport, AWS access key and
AWS region can be set on the document, on a folder or on a connection. Whatever a connection leaves
empty comes from the nearest folder above it that sets it, and then from the document.

The Properties panel (⌥⌘P) shows the settings that apply in the end, which of them are inherited,
and the exact command that an SSH connection or a tunnel runs.

Drag an item to move it. A line shows that it goes between two rows, a frame around a folder that it
goes into that folder. Dropped on the document's name it becomes the first item, and below the list
the last one, outside of all folders. Items can't be dragged while searching.

To bring an item to another open document, drag it there, or right-click it and choose **Move to
Document** or **Copy to Document**. The credentials, AWS access keys and passwords it uses come along,
and whatever it inherited before is written into it, so that it connects as it did.

Deleting a connection, folder or credential asks first. Settings > General can turn that off.

## Credentials

Each connection and folder has a Login section, where **Log in with** offers:

- **User name and password:** typed right there, with a key file if you need one. Without a password
  you are asked when you connect.
- **A saved credential**, for logins that several connections share. Open the list with the gear below
  the connections > Credentials….
- **Inherit:** the login of the folder or document, if there is one.

A credential is a user name with a password, an SSH private key with or without a passphrase, or
both. **Move Into Connections…** in the credentials window moves every credential that only one
connection uses into that connection, with its password.

An **AWS access key** is a credential too: an Access Key ID, a Secret Access Key and a region. Connections
over AWS SSM need one. Choose it under AWS in the connection, or in a folder for everything inside.
MeiConnect does not use the profiles in `~/.aws`, AWS SSO or roles. The key's user needs the permissions
`ssm:StartSession` and `ssm:TerminateSession`; a key that may do nothing else is the safest.

Passwords, passphrases and AWS secrets are stored in the macOS Keychain. Only an encrypted document can
hold them itself, see [Connection files](#connection-files). Otherwise they have to be entered again on
another Mac.

`ssh` gets passwords from MeiConnect when it asks for them, so they are never written to a file or
shown in a command.

## SSH

Sessions open in terminal tabs. A connection is made through one of these transports:

| Transport | How it connects |
| --- | --- |
| Direct | To the host |
| SSH jump host | Through another SSH server (`ssh -J`) |
| AWS SSM, SSH over SSM | SSH through Session Manager, without an open SSH port on the instance |
| AWS SSM, Session Manager shell | A shell from Session Manager, without SSH |

With a key and a password in the credential, `ssh` tries the key first and then the password, so
servers that require both work too. Your `~/.ssh/config` applies as usual.

The terminal's font and size are in Settings > Terminal. The cursor does not blink.

The editor saves a connection only when what it needs is filled in: Host, the jump host, or for
AWS SSM the target instance, an access key and a region. Values from the folder count.

<p align="center">
  <img src="docs/screenshots/editor.png" width="760" alt="Editing an SSH connection that goes through AWS Session Manager">
</p>

## Files (SFTP)

SFTP connections open a files tab: this Mac on the left, the server on the right, with a divider
you can drag. For an SSH connection, right-click it and choose Connect using SFTP (⇧⌘F), or use the
Files button in its tab: the files open in a tab next to the terminal, on the server in the
terminal's folder when the shell reports it. This Mac starts in the folder last used for that
connection.

- Each side has back, forward, up, home, a path you can type, hidden files, and columns for name,
  date, size and permissions. The sort order you choose stays for every connection. Folders stay on
  top only when sorting by name; Settings > Files or a right-click on a column header turns that off.
- Drag items from one side to the other to copy them, or use the arrow button or the right-click
  menu. Dragging to and from Finder works too.
- New folder, rename and delete on both sides. On this Mac, delete moves to the Trash.
- The keyboard works as in Finder: Return renames (Esc cancels), ⌘↓ or ⌘O opens, ⌘↑ goes to the
  enclosing folder, ⌘[ and ⌘] go back and forward, ⌘⌫ deletes, ⇧⌘N makes a folder, ⇧⌘G types a path,
  ⇧⌘. shows hidden files, ⌘C and ⌘V copy between the sides (and from Finder), Space shows Quick Look
  (this Mac), ⌥↑ and ⌥↓ go to the first and last item, and typing a name selects it. Tab goes to the
  other side.
- When a file already exists, MeiConnect shows both with size and date and asks: Replace, Keep
  Both, Skip or Stop Copying. "Do this for all remaining files" answers the rest of the copy.
- Copies run one after another in the transfer list, with progress and Stop. A stopped download
  leaves no half-finished file.

Login, key, jump host and AWS SSM work as for the terminal; MeiConnect starts `ssh` with the
server's SFTP subsystem.

<p align="center">
  <img src="docs/screenshots/files.png" width="820" alt="The files tab: this Mac on the left, the server on the right">
</p>

## Tunnels

Ports can be forwarded in two ways:

- **On an SSH connection:** the ports open and close with the terminal session.
- **As a Tunnel:** an item without a terminal. Its tab shows whether the tunnel is up, its ports
  and the messages of the connection.

A tunnel can have any number of ports:

| Location | What it does |
| --- | --- |
| Local | A port on this Mac reaches a destination that the server can reach |
| Remote | A port on the server reaches a destination that this Mac can reach |
| SOCKS | A SOCKS proxy on this Mac |

**Add from Clipboard** reads one port per line. Text after ` #` becomes the description:

```
45001:10.0.0.5:3389 # web-1 RDP
-L 45002:10.0.0.6:3389
-R 9000:localhost:8080
-D 1080
LocalForward 45003 10.0.0.7:5432
```

It also accepts a whole `ssh -L … -L …` command.

Tunnels run over one SSH connection or over AWS SSM port forwarding. With SSM port forwarding, each
port has its own session, no SSH is needed on the instance, and only Local ports are possible.

<p align="center">
  <img src="docs/screenshots/tunnels.png" width="760" alt="A tunnel tab with three forwards">
</p>

## Remote Desktop

RDP sessions open in tabs: directly, through an SSH jump host, or over AWS SSM.

- **Size:** the desktop follows the size of the tab. Settings > Remote Desktop can use the full
  resolution of Retina displays.
- **Certificates:** MeiConnect shows a server's certificate when macOS cannot confirm it. Once
  trusted, it is remembered, and you are warned when it changes.
- **Clipboard:** copied text goes both ways. It can be turned off in general or per connection.
- **Shared folders:** folders on this Mac appear as drives under This PC on the server. The server
  can read, change and delete what is in them. Choose them in the connection's editor, under
  "Share with the server".
- **Keyboard:** ⌘A, ⌘C, ⌘F, ⌘S, ⌘V, ⌘X and ⌘Z act as Ctrl on the server. ⌘ alone is the Windows key. Other
  shortcuts with ⌘ belong to MeiConnect, or go to the server as Windows key shortcuts when
  MeiConnect does not use them.
- **Ctrl+Alt+Delete** is in the Connection menu.

## Navigation panel and full screen

View > Navigation Panel has three modes:

- **Show:** the panel stays beside the sessions.
- **Auto-hide:** it slides in over the session when the pointer rests on the left edge of the
  window, also in full screen. Settings > Appearance sets the delay: 0.2, 0.5, 1 or 1.5 seconds.
  It stays open until you open a connection, edit something or click beside it.
- **Hide:** it stays away until you bring it back.

The tabs sit in the title bar row, beside the panel. Drag a tab to put it somewhere else in the row; right-click it for the same menu as its connection in the panel, and to close tabs. ⌥⌘T hides the toolbar buttons at the right end of that row. Connections that are open have a filled icon and an eject
button that disconnects them.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘↩ | Connect the selected item |
| ⌘I | Edit the selected item |
| ⇧⌘F | Connect using SFTP: the files of the selected SSH connection, or of the SSH tab on show |
| ⌘T | New SSH connection |
| ⇧⌘N | New folder |
| ⌘W | Close the tab |
| ⌘N | New document |
| ⌘O | Open a document |
| ⌘S | Save |
| ⌥⇧⌘S | Save As |
| ⇧⌘W | Close the document |
| ⌃⌘S | Hide or bring back the navigation panel |
| ⌥⌘T | Show or hide the toolbar buttons |
| ⌥⌘P | Show or hide Properties |
| ⌘, | Settings |
| ⌘Q | Quit |

While a Remote Desktop session has the keyboard, the keys listed under
[Remote Desktop](#remote-desktop) go to the server instead.

## Settings

| Page | What is there |
| --- | --- |
| General | Updates, and the questions before closing a tab, quitting or deleting |
| Appearance | Light, dark or like macOS; the navigation panel and its delay |
| Connection Files | Auto-save; the open files with their location and password |
| Terminal | Font and size, with a preview; whether Option is the Meta key (off by default, so ⌥ types characters like @) |
| Files | Folders on top when sorting by name |
| Remote Desktop | Clipboard and Retina resolution |
| SSH | Which `ssh` program to use |

## Not done yet

- Starting a tunnel automatically: the switch is saved, but has no effect yet.
- RDP: sound, copying files or pictures through the clipboard, several screens, and RD Gateway.
- Importing from `~/.ssh/config`.
- Signing in to AWS SSO and choosing instances from a list.

The plan is in [docs/roadmap.md](docs/roadmap.md), and what changed in each version is in
[CHANGELOG.md](CHANGELOG.md).

## Building from source

Needs Xcode and [Homebrew](https://brew.sh).

```sh
brew install xcodegen cmake ninja pkgconf
brew install --cask session-manager-plugin
scripts/build-freerdp.sh    # once; builds FreeRDP and OpenSSL, takes a few minutes
scripts/build-session-manager-plugin.sh    # once; Amazon's plugin for Apple silicon and Intel
xcodegen generate
open MeiConnect.xcodeproj
```

If Xcode's Metal toolchain is not installed, build on the command line and leave out SwiftTerm's shaders:

```sh
xcodebuild -project MeiConnect.xcodeproj -scheme MeiConnect -derivedDataPath build \
  -skipPackagePluginValidation -skipMacroValidation EXCLUDED_SOURCE_FILE_NAMES=Shaders.metal build
```

The logic without a user interface has its own tests:

```sh
swift test --package-path Packages/MeiConnectCore
```

How to make a release is described in [docs/releasing.md](docs/releasing.md).

| Path | What |
| --- | --- |
| `App/Sources` | The app: windows, editors, sessions, RDP, Keychain, updates |
| `Packages/MeiConnectCore` | Documents, inheritance, commands, encryption and update checks, without a user interface |
| `scripts` | Building FreeRDP, preparing the Session Manager plugin and making a release |
| `docs` | Document format, releasing and roadmap |
| `project.yml` | The Xcode project, for XcodeGen |

## Licenses

Copyright © 2026 Jacob Berelman.

MeiConnect contains [FreeRDP](https://www.freerdp.com) (Apache License 2.0),
[OpenSSL](https://www.openssl.org) (Apache License 2.0),
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT License) and Amazon's
[Session Manager plugin](https://github.com/aws/session-manager-plugin) (Apache License 2.0). Their license texts are inside
the app and open from its About window.

MeiConnect is not connected to Royal Apps, Microsoft or Amazon.
