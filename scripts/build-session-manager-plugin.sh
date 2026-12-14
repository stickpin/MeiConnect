#!/bin/bash
# Makes the Session Manager plugin that goes into the app, for Apple silicon and Intel, from Amazon's
# own signed programs. Run it once before building the app.
#
# Needs:   the Apple silicon plugin on this Mac: brew install --cask session-manager-plugin
#          The Intel one is downloaded from Amazon.
# Result:  build/deps/session-manager-plugin/{session-manager-plugin,licenses}; build/ is not in git.
set -euo pipefail

VERSION=1.2.896.0
INTEL_SHA256=66e826fd48a6a6d06ad06b0892805986f7c455295b61974f99cb2a43d29624d7
INSTALLED=/usr/local/sessionmanagerplugin

cd "$(dirname "$0")/.."
OUT="$PWD/build/deps/session-manager-plugin"
INTEL="$OUT/x86_64"
mkdir -p "$INTEL" "$OUT/licenses"
if [[ ! -f "$INTEL/sessionmanager-bundle.zip" ]]; then
    curl -fL --retry 3 -o "$INTEL/bundle.part" \
        "https://s3.amazonaws.com/session-manager-downloads/plugin/$VERSION/mac/sessionmanager-bundle.zip"
    mv "$INTEL/bundle.part" "$INTEL/sessionmanager-bundle.zip"
fi
echo "$INTEL_SHA256  $INTEL/sessionmanager-bundle.zip" | shasum -a 256 -c -
unzip -q -o "$INTEL/sessionmanager-bundle.zip" -d "$INTEL"

ARM="$INSTALLED/bin/session-manager-plugin"
X86="$INTEL/sessionmanager-bundle/bin/session-manager-plugin"
[[ -x "$ARM" ]] || { echo "Install the plugin first: brew install --cask session-manager-plugin" >&2; exit 1; }
for program in "$ARM" "$X86"; do
    codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "94KV3E626L"' "$program" \
        || { echo "$program is not signed by Amazon." >&2; exit 1; }
done
[[ "$("$ARM" --version)" == "$VERSION" ]] || { echo "$ARM is not version $VERSION." >&2; exit 1; }

# Each half keeps Amazon's signature.
lipo -create "$ARM" "$X86" -output "$OUT/session-manager-plugin"
chmod 755 "$OUT/session-manager-plugin"
codesign --verify --strict --all-architectures "$OUT/session-manager-plugin"
{ cat "$INSTALLED/NOTICE"; printf '\n\n'; cat "$INSTALLED/LICENSE"; printf '\n\n'; cat "$INSTALLED/THIRD-PARTY"; } \
    > "$OUT/licenses/Session Manager plugin.txt"
echo "Session Manager plugin $VERSION ($(lipo -archs "$OUT/session-manager-plugin")) is in $OUT"
