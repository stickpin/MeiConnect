#!/bin/bash
# Builds the static FreeRDP library (with its own OpenSSL) that MeiConnect links into the
# app, so the finished app needs nothing from Homebrew. Run it once before building the app.
#
# Needs:   brew install cmake ninja pkgconf
# Result:  build/deps/freerdp/{include,lib/libMeiFreeRDP.a,licenses}; build/ is not in git.
# Options: FREERDP_ARCHS="arm64 x86_64" for a universal library (default: this Mac's own).
set -euo pipefail

FREERDP_VERSION=3.34.2
FREERDP_SHA256=257b0a89562166adc3e752a2425a4e26dead741f2eaed8afefb741c8f631d187
OPENSSL_VERSION=3.5.10
OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
DEPLOYMENT_TARGET=14.0
ARCHS="${FREERDP_ARCHS:-$(uname -m)}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPS="$ROOT/build/deps"
PREFIX="$DEPS/freerdp"
STAMP="$PREFIX/.stamp"
JOBS="$(sysctl -n hw.ncpu)"
WANT="$(shasum -a 256 < "$ROOT/scripts/build-freerdp.sh" | cut -d' ' -f1) $ARCHS"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$WANT" ]]; then
    echo "FreeRDP $FREERDP_VERSION ($ARCHS) is already built."
    exit 0
fi

# fetch <url> <sha256> <file>
fetch() {
    if [[ ! -f "$3" ]]; then
        curl -fL --retry 3 -o "$3.part" "$1"
        mv "$3.part" "$3"
    fi
    echo "$2  $3" | shasum -a 256 -c -
}

mkdir -p "$DEPS/src"
fetch "https://github.com/FreeRDP/FreeRDP/archive/refs/tags/$FREERDP_VERSION.tar.gz" \
    "$FREERDP_SHA256" "$DEPS/src/FreeRDP-$FREERDP_VERSION.tar.gz"
fetch "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz" \
    "$OPENSSL_SHA256" "$DEPS/src/openssl-$OPENSSL_VERSION.tar.gz"

SRC="$DEPS/src/FreeRDP-$FREERDP_VERSION"
rm -rf "$SRC" "$DEPS/work" "$PREFIX"
tar -xzf "$SRC.tar.gz" -C "$DEPS/src"
mkdir -p "$PREFIX/lib" "$PREFIX/licenses"

LIBS=()
for ARCH in $ARCHS; do
    WORK="$DEPS/work/$ARCH"
    OUT="$WORK/out"
    mkdir -p "$WORK"

    echo "== OpenSSL $OPENSSL_VERSION ($ARCH)"
    tar -xzf "$DEPS/src/openssl-$OPENSSL_VERSION.tar.gz" -C "$WORK"
    SSL="$WORK/openssl-$OPENSSL_VERSION"
    # macOS keeps its certificate authorities in /private/etc/ssl/cert.pem.
    (cd "$SSL" && ./Configure "darwin64-$ARCH-cc" no-shared no-module no-tests no-apps no-docs \
        no-autoload-config --openssldir=/private/etc/ssl "-mmacosx-version-min=$DEPLOYMENT_TARGET" \
        && make -s -j"$JOBS" build_libs)

    echo "== FreeRDP $FREERDP_VERSION ($ARCH)"
    CROSS=()
    if [[ "$ARCH" != "$(uname -m)" ]]; then
        CROSS=(-DCMAKE_SYSTEM_NAME=Darwin "-DCMAKE_SYSTEM_PROCESSOR=$ARCH")
    fi
    cmake -S "$SRC" -B "$WORK/cmake" -G Ninja ${CROSS[@]+"${CROSS[@]}"} \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$OUT" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
        -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
        -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
        -DOPENSSL_ROOT_DIR="$SSL" -DOPENSSL_USE_STATIC_LIBS=ON -DOPENSSL_INCLUDE_DIR="$SSL/include" \
        -DOPENSSL_SSL_LIBRARY="$SSL/libssl.a" -DOPENSSL_CRYPTO_LIBRARY="$SSL/libcrypto.a" \
        -DWITH_INTERNAL_MD4=ON -DWITH_INTERNAL_MD5=ON -DWITH_INTERNAL_RC4=ON \
        -DBUILD_SHARED_LIBS=OFF -DBUILTIN_CHANNELS=ON -DBUILD_TESTING=OFF -DBUILD_TESTING_INTERNAL=OFF \
        -DWITH_CLIENT=OFF -DWITH_CLIENT_COMMON=ON -DWITH_CLIENT_SDL=OFF -DWITH_CLIENT_MAC=OFF \
        -DWITH_SERVER=OFF -DWITH_SHADOW=OFF -DWITH_PROXY=OFF -DWITH_SAMPLE=OFF -DWITH_WINPR_TOOLS=OFF \
        -DWITH_X11=OFF -DWITH_WAYLAND=OFF -DWITH_MANPAGES=OFF -DWITH_AAD=OFF -DWITH_WEBVIEW=OFF \
        -DWITH_FFMPEG=OFF -DWITH_VIDEO_FFMPEG=OFF -DWITH_DSP_FFMPEG=OFF -DWITH_SWSCALE=OFF -DWITH_OPENH264=OFF \
        -DWITH_CUPS=OFF -DWITH_PCSC=OFF -DWITH_FUSE=OFF -DWITH_KRB5=OFF -DWITH_OPUS=OFF -DWITH_JPEG=OFF \
        -DWITH_JSON_DISABLED=ON -DWITH_WINPR_JSON=OFF -DWITH_URIPARSER=OFF -DWITH_FDK_AAC=OFF -DWITH_FAAD2=OFF \
        -DCHANNEL_URBDRC=OFF -DCHANNEL_PRINTER=OFF -DCHANNEL_SMARTCARD=OFF -DCHANNEL_RDPECAM=OFF \
        -DCHANNEL_RDPEWA=OFF -DCHANNEL_SSHAGENT=OFF -DCHANNEL_TSMF=OFF -DCHANNEL_SERIAL=OFF -DCHANNEL_PARALLEL=OFF
    ninja -C "$WORK/cmake" install

    # One archive, so Xcode links a single file whatever libraries FreeRDP splits into.
    LIB="$WORK/libMeiFreeRDP.a"
    find "$OUT/lib" -name '*.a' -print0 | xargs -0 xcrun libtool -static -no_warning_for_no_symbols \
        -o "$LIB" "$SSL/libssl.a" "$SSL/libcrypto.a"
    LIBS+=("$LIB")
    [[ -d "$PREFIX/include" ]] || cp -R "$OUT/include" "$PREFIX/include"
    cp "$SSL/LICENSE.txt" "$PREFIX/licenses/OpenSSL.txt"
done

lipo -create "${LIBS[@]}" -output "$PREFIX/lib/libMeiFreeRDP.a"
cp "$SRC/LICENSE" "$PREFIX/licenses/FreeRDP.txt"
rm -rf "$DEPS/work"
echo "$WANT" > "$STAMP"
echo "FreeRDP $FREERDP_VERSION ($ARCHS) is ready in $PREFIX"
