# Changes

Each section is also the release note that the app shows for an update.

## Next

- SFTP connections open a file browser: folders with size, date and permissions, back, up, home and a path you can type. Drop files from Finder to upload them, drag them out to download them, or use Upload… and Download…. New folder, rename and delete too, and a transfer list with progress and Stop.
- When a file already exists, MeiConnect asks: Replace, Replace All, Keep Both or Skip.
- Right-click an SSH connection and choose Connect using SFTP (⇧⌘F): with its terminal open, the files appear beside it, starting in the terminal's folder when the shell tells it; otherwise in a tab of their own. In an SSH tab, the Files button shows and hides them.
- Login, key, jump host and AWS SSM work for files as they do for the terminal.

## 1.2.2

- The connection editor saves only when the required fields are filled in: Host, the jump host, or for AWS SSM the target instance, an access key and a region. Values from the folder count. Empty required fields say "required", get a red frame, and the note next to Cancel takes you to the first one.
- AWS SSM always uses Target instance. Connections that kept the instance in Host get it copied over once.

## 1.2.1

- A stored password shows as dots, and the eye next to it shows it in clear text. This works for logins in connections and folders, credentials and AWS secret keys.
- Typing replaces a stored password, and emptying the field removes it when you save. The Remove buttons are gone.
- The auto-hide panel opens at the place in the connections list where you left it.

## 1.2

- The connections list is rebuilt on macOS's own outline list: right-click works on every row and always on the row under the pointer, and dragging follows the usual macOS rules.
- No more empty line at the end of the right-click menu.
- When an SSH connection over AWS SSM ends before the server answers, the terminal shows what Amazon's plugin said about it.

## 1.1

- AWS Session Manager works without the AWS CLI. Amazon's plugin is inside the app, for Apple silicon and Intel.
- AWS access keys are credentials now, chosen in a connection or a folder. Profiles from `~/.aws` are no longer used: connections over AWS SSM need an access key once.
- An encrypted connection file can keep your passwords and AWS keys, so that it works on another Mac.
- Move or copy connections and folders to another open document, with everything they need.
- New tunnels run over SSH, unless you choose AWS Session Manager.
- User name, password and key file can be typed directly in a connection or folder, without a credential.
- MeiConnect asks before it deletes a connection, folder or credential. You can turn that off.
- The auto-hide panel stays open until you open or edit something, or click beside it.
- The connections panel is wider, and dragging in it is reliable.

## 1.0

The first release.

- SSH in terminal tabs: directly, through a jump host, or over AWS Session Manager, with a password, a private key or both.
- Session Manager shells, without SSH.
- Tunnels: several ports on one connection, over SSH or AWS Session Manager.
- Remote Desktop (RDP) in tabs: directly, through a jump host or over AWS Session Manager, with clipboard and shared folders.
- Folders that pass their settings on to the connections inside them.
- Connection files that you keep where you want, with optional auto-save, encryption and Touch ID.
- Import from Royal TSX.
- Updates from within the app.
