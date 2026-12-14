# MeiConnect

A macOS connection manager in the spirit of RoyalTSX: a navigation tree of documents,
folders and connections, with sessions in tabs, and first-class AWS Systems Manager support.

**Status:** milestone 1 (app shell, documents, SSH). See [docs/roadmap.md](docs/roadmap.md).

## What works today

- Documents (`.meiconnect`, JSON) with nested folders. Folders pass AWS profile and region,
  user, port, credential, transport and terminal choice down to the connections inside them.
- Documents live wherever you want (File > Save As), save automatically or only with ⌘S, and can
  be encrypted with a password (AES-256) and unlocked with Touch ID. See
  [docs/document-format.md](docs/document-format.md).
- Navigation panel with three modes: **Show**, **Auto-hide** (slides in when the pointer
  rests on the left edge of the window, after a delay chosen in Settings) and **Hide** (⌃⌘S toggles it).
- Light and dark appearance (follows macOS, or forced in Settings).
- SSH connections, direct, through a jump host, or over AWS SSM (`AWS-StartSSHSession`
  as the SSH `ProxyCommand`), plus plain Session Manager shells.
- Sessions open in **iTerm2** by default, or in a built-in terminal tab (SwiftTerm).
- Credentials (password or SSH key). Secrets go to the macOS Keychain; OpenSSH asks
  MeiConnect for them through `SSH_ASKPASS`, so no key or password file is written to disk.
- Properties inspector showing effective settings and the exact command that will run.

- **RDP** in a tab (FreeRDP), direct, through an SSH jump host, or over AWS SSM. The desktop
  follows the tab's size, and copied text goes both ways. ⌘C, ⌘V and the like act as Ctrl on
  the server; ⌘ alone is the Windows key. Servers' certificates are trusted once, then remembered. Each
  connection can share folders on this Mac, which the server sees as drives.

SFTP connections can be created and saved now; their sessions arrive in a later milestone.

## Requirements

- macOS 14 (Sonoma) or later
- iTerm2 (optional, for sessions in iTerm2)
- For SSM: AWS CLI v2 and the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/install-plugin-macos-overview.html)
  on your `PATH` (`brew install awscli session-manager-plugin`)

## Getting a build

Every push builds on GitHub Actions. Open the latest run of the **Build** workflow, download
the `MeiConnect-…` artifact and unzip it. The app is ad-hoc signed, not notarized, so the
first time run:

```sh
xattr -dr com.apple.quarantine MeiConnect.app
```

The first time MeiConnect opens a session in iTerm2, macOS asks whether MeiConnect may
control iTerm2. Allow it (System Settings > Privacy & Security > Automation).

## Building locally

```sh
brew install xcodegen cmake ninja pkgconf
scripts/build-freerdp.sh   # once, a few minutes
xcodegen generate
open MeiConnect.xcodeproj
```

Core logic lives in `Packages/MeiConnectCore` and has its own tests:

```sh
swift test --package-path Packages/MeiConnectCore
```

## Layout

| Path | What |
| --- | --- |
| `Packages/MeiConnectCore` | Document model, inheritance, command building, iTerm2 scripting. No UI. |
| `App/Sources` | SwiftUI app: sidebar, tabs, editors, Keychain, session launching. |
| `project.yml` | XcodeGen project definition. |
| `docs/` | Document format and roadmap. |
