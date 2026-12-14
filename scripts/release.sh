#!/bin/bash
# Builds the Release app for both Apple silicon and Intel, and the two files for the update server.
#
# Needs:   scripts/build-freerdp.sh run with FREERDP_ARCHS="arm64 x86_64", and xcodegen
#          scripts/build-session-manager-plugin.sh run
# Result:  build/Build/Products/Release/MeiConnect.app
#          build/release/<version>/MeiConnect-<version>.zip and latest.json
# The version comes from project.yml, the notes from its section in CHANGELOG.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(sed -nE 's/^ *CFBundleShortVersionString: "(.*)"$/\1/p' project.yml)"
MINIMUM="$(sed -nE 's/^ *LSMinimumSystemVersion: "(.*)"$/\1/p' project.yml)"
APP="build/Build/Products/Release/MeiConnect.app"
OUT="build/release/$VERSION"
NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT
awk -v head="## $VERSION" '/^## / { found = ($0 == head); next } found' CHANGELOG.md > "$NOTES"
grep -q '[^[:space:]]' "$NOTES" || { echo "CHANGELOG.md has no section \"## $VERSION\"." >&2; exit 1; }

# SwiftTerm's Metal shaders need Xcode's Metal toolchain; without them it draws with Core Graphics.
EXTRA=()
xcrun metal --version > /dev/null 2>&1 || EXTRA+=(EXCLUDED_SOURCE_FILE_NAMES=Shaders.metal)

xcodegen generate --quiet
rm -rf "$APP"
xcodebuild -project MeiConnect.xcodeproj -scheme MeiConnect -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build \
    -skipPackagePluginValidation -skipMacroValidation \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES ${EXTRA[@]+"${EXTRA[@]}"} \
    build > build/release.log 2>&1 || { grep -E "error:" build/release.log >&2; exit 1; }
codesign --verify --deep --strict "$APP"

mkdir -p "$OUT"
rm -f "$OUT/MeiConnect-$VERSION.zip" "$OUT/latest.json"
ditto -c -k --keepParent --norsrc "$APP" "$OUT/MeiConnect-$VERSION.zip"
swift scripts/sign-update.swift sign "$VERSION" "$OUT/MeiConnect-$VERSION.zip" "$MINIMUM" "$NOTES" "$OUT/latest.json"
echo "MeiConnect $VERSION is in $APP"
echo "For the update server: $OUT (upload the zip first, then latest.json)"
