# The `.meiconnect` document format

A document is UTF-8 JSON. It holds no passwords unless it is [encrypted](#encrypted-documents);
they are in the macOS Keychain.

```json
{
  "format": "meiconnect/1",
  "id": "…",
  "name": "Production",
  "settings": { "aws": { "key": "…", "region": "eu-west-1" } },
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
  ],
  "awsKeys": [
    { "id": "…", "name": "Production", "accessKeyID": "AKIA…", "secretRef": "aws-…", "region": "eu-west-1" }
  ]
}
```

- `type`: `folder`, `ssh`, `rdp`, `sftp`, `tunnel`.
- `settings` (on the document, folders and connections): `aws`, `user`, `port`, `credential`
  (an id from `credentials`), `login` (a credential of its own, with the same fields and an empty
  `name`, used instead of `credential`), `transport` (`kind`: `direct`, `ssh-jump`, `ssm`).
  A field that is missing is inherited from the nearest folder above, then the document.
  `aws` has a `key` (an id from `awsKeys`) and a `region`, used instead of the key's own.
  `credential` and `login` count as one field: either replaces whichever is inherited.
- `secretRef` and `passphraseRef` name a generic password in the login Keychain (service
  `app.meiconnect.secrets`), or an entry in `secrets`.
- `secrets` (only in encrypted documents): passwords by those names. `keepsSecrets` is true when new
  passwords go there too.
- `rdp` (on RDP connections): `clipboard` (true or false; missing follows the app's setting) and
  `folders`, a list of paths on this Mac that the server sees as drives.

## Encrypted documents

With a password, the file holds a readable header and the document above, encrypted:

```json
{
  "format": "meiconnect-encrypted/1",
  "kdf": { "name": "PBKDF2-HMAC-SHA256", "iterations": 600000, "salt": "base64" },
  "cipher": "AES-256-GCM",
  "data": "base64 of nonce, ciphertext and tag"
}
```

The format is `meiconnect-encrypted/2` when the document holds `secrets` or `awsKeys`, so that older
versions refuse it instead of losing them when they save.

The key is derived from the password (in Unicode NFC). The additional authenticated data is
`format|kdf name|iterations|salt in base64|cipher`. Each password gets a new salt.

Touch ID never replaces the password. On one Mac, the derived key can also be kept in
`~/Library/Application Support/MeiConnect/TouchID`, encrypted for a Secure Enclave key that only
works after a fingerprint. Adding or removing fingerprints makes it unusable, and the password
is needed again.
