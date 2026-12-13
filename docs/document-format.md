# The `.meiconnect` document format

A document is UTF-8 JSON. Secrets are never stored in it.

```json
{
  "format": "meiconnect/1",
  "id": "…",
  "name": "Production",
  "settings": { "aws": { "profile": "prod-sso", "region": "eu-west-1" } },
  "items": [
    {
      "id": "…", "type": "folder", "name": "AWS eu-west-1",
      "settings": { "user": "ec2-user", "transport": { "kind": "ssm", "ssmMode": "ssh" } },
      "children": [
        { "id": "…", "type": "ssh", "name": "web-1",
          "settings": { "transport": { "kind": "ssm", "target": "i-0abc123", "ssmMode": "ssh" } } }
      ]
    }
  ],
  "credentials": [
    { "id": "…", "name": "Deploy key", "kind": "ssh-key", "keyPath": "~/.ssh/deploy", "secretRef": "cred-…" }
  ]
}
```

- `type`: `folder`, `ssh`, `rdp`, `sftp`, `tunnel`.
- `settings` (on the document, folders and connections): `aws`, `user`, `port`, `credential`,
  `transport` (`kind`: `direct`, `ssh-jump`, `ssm`), `terminal` (`iterm2`, `builtin`).
  A field that is missing is inherited from the nearest folder above, then the document.
- `secretRef` names a generic password in the login Keychain (service `app.meiconnect.secrets`).
