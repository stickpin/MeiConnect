# Changes

Each section is also the release note that the app shows for an update.

## 1.1

- AWS Session Manager works without the AWS CLI. Amazon's plugin is inside the app, for Apple silicon and Intel.
- AWS access keys are credentials now, chosen in a connection or a folder. Profiles from `~/.aws` are no longer used: connections over AWS SSM need an access key once.
- An encrypted connection file can keep your passwords and AWS keys, so that it works on another Mac.
- Move or copy connections and folders to another open document, with everything they need.
- New tunnels run over SSH, unless you choose AWS Session Manager.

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
