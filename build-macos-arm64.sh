#!/bin/bash
# Build maptool and compare_assets for Apple Silicon. Run on an arm64 Mac from the build
# directory:
#   mkdir -p build-macos-arm64 && cd build-macos-arm64 && bash ../build-macos-arm64.sh
# Needs the Xcode command line tools and cmake. taf-cpp-client is not built.
#
# Qt never published arm64 binaries for Qt 5, and Homebrew's qt@5 is deprecated and only
# runs on the macOS release it was built for or later. So build a static Qt: the result is
# self-contained binaries for macOS 11+.
#
# The default platform plugin is offscreen. maptool is a console program that uses
# QApplication only to draw images; with the cocoa plugin each run would show a Dock icon
# and need a logged-in desktop. Offscreen still uses the system fonts (CoreText).
# OpenGL is off because current SDKs no longer have the AGL framework Qt 5 links with it.
#
# QT_PREFIX: where Qt is installed, and reused from if already there. If you change the Qt
# version or configure options, change the default path too so Qt gets rebuilt.
set -euo pipefail

SOURCE_DIR=$(cd "$(dirname "$0")" && pwd)
QT_PREFIX=${QT_PREFIX:-$HOME/.cache/taftoolbox/qt-5.15.19-static-arm64-offscreen}
QT_VERSION=5.15.19
QT_SHA256=51e91c73abacab81e64efd01bf95794e79c0e605ad80947a024769f0dd620a32
export MACOSX_DEPLOYMENT_TARGET=11.0
JOBS=$(sysctl -n hw.ncpu)

if [ "$(uname -sm)" != "Darwin arm64" ]; then
    echo "This script must run on an Apple Silicon Mac" >&2
    exit 1
fi

if [ ! -f "$QT_PREFIX/lib/cmake/Qt5Widgets/Qt5WidgetsConfig.cmake" ]; then
    QT_WORK=$(mktemp -d)
    trap 'rm -rf "$QT_WORK"' EXIT
    QT_NAME=qtbase-everywhere-opensource-src-$QT_VERSION
    curl -fL --retry 3 -o "$QT_WORK/qtbase.tar.xz" \
        "https://download.qt.io/archive/qt/5.15/$QT_VERSION/submodules/$QT_NAME.tar.xz"
    echo "$QT_SHA256  $QT_WORK/qtbase.tar.xz" | shasum -a 256 -c -
    mkdir "$QT_WORK/src" "$QT_WORK/build"
    tar -xf "$QT_WORK/qtbase.tar.xz" -C "$QT_WORK/src" --strip-components=1
    (
        cd "$QT_WORK/build"
        ../src/configure \
            -prefix "$QT_PREFIX" \
            -opensource -confirm-license \
            -release -static \
            -qpa offscreen -no-opengl -no-dbus -no-cups \
            -no-openssl -no-icu -no-glib -no-zstd -no-pkg-config -no-fontconfig \
            -qt-pcre -qt-zlib -qt-libpng -qt-freetype -qt-harfbuzz \
            -no-libjpeg -no-gif \
            -no-feature-sql -no-feature-testlib -no-feature-concurrent \
            -nomake examples -nomake tests \
            QMAKE_APPLE_DEVICE_ARCHS=arm64 \
            QMAKE_MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET
        make -j"$JOBS"
        make install
    )
fi

cmake \
    -DBUILD_CPP_CLIENT=OFF \
    -DCMAKE_INSTALL_PREFIX="$PWD" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET \
    -DCMAKE_PREFIX_PATH="$QT_PREFIX" \
    "$SOURCE_DIR"
cmake --build . --parallel "$JOBS"
cmake --install . --strip

for exe in bin/maptool bin/compare_assets; do
    # Stripping can invalidate the linker's ad-hoc signature, and arm64 macOS kills
    # binaries without a valid one.
    codesign --force --sign - "$exe"
    codesign --verify --strict "$exe"

    # Anything outside the OS here would be missing on a player's Mac.
    if otool -L "$exe" | tail -n +2 | grep -vE '^[[:space:]]+(/usr/lib/|/System/Library/)'; then
        echo "$exe links against non-system libraries (above)" >&2
        exit 1
    fi
done
