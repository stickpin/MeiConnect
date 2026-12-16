# Making a release

1. Set `CFBundleShortVersionString` in `project.yml`, and add a section for the version to
   `CHANGELOG.md`. The section is what the app shows as release notes.
2. Once per Mac, build FreeRDP for both processor types:
   `FREERDP_ARCHS="arm64 x86_64" scripts/build-freerdp.sh`
3. Run `scripts/release.sh`. It builds `build/Build/Products/Release/MeiConnect.app` and puts the
   files for the update server in `build/release/<version>/`.
4. Upload these to `https://meiapps.s3.eu-central-1.amazonaws.com/meiconnect/`, in this order:
   1. `MeiConnect-<version>.zip`
   2. `latest.json`

   Both must be publicly readable. The order matters: once `latest.json` is there, installed copies
   look for the zip. Never change a zip after signing it; run the script again instead.
5. Tag `v<version>`, push it, and create the GitHub release "MeiConnect <version>" with the
   same zip attached. Its notes are the CHANGELOG section, starting with the download badge:

   ```
   [![Downloads for this release](https://img.shields.io/github/downloads/stickpin/MeiConnect/v<version>/total.svg)](https://github.com/stickpin/MeiConnect/releases/v<version>)
   ```

## The signing key

`latest.json` holds the version, the notes, and the size and SHA-256 hash of the zip, with an Ed25519
signature over all of them. The app has the public key built in (`Updater.publicKey`) and refuses
everything else, so write access to the bucket is not enough to replace the app.

The private key is in the login Keychain of the Mac that makes the releases, as the password item
"MeiConnect update signing key". It is not in this repository. **Keep a backup:** without this key,
installed copies accept no further updates and have to be replaced by hand.
