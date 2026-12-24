# Changes

Each section is also the release note that the app shows for an update.

## 1.4.1

- With more tabs than fit, the tab row scrolls: swipe sideways on the trackpad, or turn the mouse wheel. The tab you switch to, or open, slides into view.

## 1.4.0

- The app icon also works in the Clear and Tinted icon styles, like MeiRadio's: the symbol is its own vector layer over a light or dark background.

## 1.3.9

- The app icon follows "Icon & widget style" in System Settings > Appearance, everywhere and also while MeiConnect is closed: Default (the light icon), Dark, Clear or Tinted. Before macOS 26 it is the light icon. The App icon setting and the Dock plug-in from 1.3.8 are gone.

## 1.3.8

- New icon, without "MEI" and with a larger symbol, in a dark and a light version. Settings > Appearance > App icon: Automatic (light in light mode, dark in dark mode), Light or Dark. The Dock shows the chosen icon also while MeiConnect is closed (if it is kept in the Dock; after the update, quit and open MeiConnect once). The app switcher and About show it too. Finder shows the light or dark icon macOS chooses by the icon style in System Settings > Appearance (macOS 26 and later).

## 1.3.7

- Files: with two Files tabs open, a folder dropped into the tab on show could land on the other tab's server, in the folder that tab was showing. Tabs behind the one on show no longer take drops.
- Files: the copy questions show the full path, and the server's bare "Failure" is explained.

## 1.3.6

- Tunnels: + and − below the ports of an open tunnel. + asks for a port with its location and IP version (or takes a pasted line such as `45001:10.0.0.5:3389 # web`), − removes the selected ones. The change is saved in the connection and the tunnel reconnects.
- Reconnect: when a session has ended but its tab is still open, Reconnect in the tab's and the connection's right-click menu starts it again in the same tab. In an ended terminal, Return does the same.

## 1.3.5

- Terminal: Option now types characters as on your keyboard, so @ (⌥L on a German keyboard), €, [ ] { } | and ~ work. ⌥← and ⌥→ still move by word. Settings > Terminal > "Use Option as Meta key" brings back Meta for the left or both Option keys.
- Files: when an item in a folder can't be copied (for example "Permission denied"), MeiConnect names it and asks: Skip, Try Again or Stop Copying, with "Skip all further errors in this copy". The rest of the folder goes on. At the end the row says how many were copied and how many failed, and Show lists each failed path with its reason.

## 1.3.4

- Files: the transfer list shows when each copy started and finished, to the second, and how long it took.

## 1.3.3

- Right-click a tab for the same menu as its connection in the panel (Connect, Connect using SFTP, Disconnect, Edit…, and so on), plus Close Tab, Close Other Tabs and Close Tabs to the Right.
- Drag a tab along the tab row to put it somewhere else.
- Files: the keyboard works as in Finder. Return renames in place (Esc cancels), ⌘↓ or ⌘O opens, ⌘↑ goes up, ⌘[ and ⌘] go back and forward, ⌘⌫ deletes, ⇧⌘N makes "untitled folder" ready to rename, ⇧⌘G types a path, ⇧⌘. shows hidden files, ⌘C and ⌘V copy between the sides (and from Finder), Space shows Quick Look for files on this Mac, ⌥↑ and ⌥↓ go to the first and last item, and typing selects by name. Tab goes to the other side.

## 1.3.2

- The tabs moved up into the title bar row, so there is no empty row above them any more. Connect, New and Properties sit at the right end of that row; Hide Toolbar (⌥⌘T) hides only these buttons. An empty part of the row moves the window. In full screen the tabs are at the very top, as before.
- The README has screenshots.

## 1.3.1

- The files tab remembers the sort order you choose by clicking a column, for every connection and after a restart, until you change it.
- Folders stay on top only when sorting by name, like Finder. Sorted by date, size or permissions, folders and files are mixed. Settings > Files, or right-click a column header, turns folders on top off.

## 1.3

- SFTP connections open a files tab: this Mac on the left, the server on the right, with a divider you can drag. Each side has folders with size, date and permissions, back, forward, up, home and a path you can type.
- Drag files from one side to the other to upload or download them, or use the arrow button or the right-click menu. Dragging to and from Finder works too. New folder, rename and delete on both sides (on this Mac into the Trash), and a transfer list with progress and Stop.
- When a file already exists, MeiConnect shows both with size and date, marks the newer one, and asks: Replace, Keep Both, Skip or Stop Copying. "Do this for all remaining files" answers the rest of the copy at once.
- Right-click an SSH connection and choose Connect using SFTP (⇧⌘F), or use the Files button in its tab: the files open in a tab next to the terminal, on the server starting in the terminal's folder when the shell tells it. This Mac starts in the folder last used for that connection.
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
