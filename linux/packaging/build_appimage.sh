#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UNAME_ARCH="$(uname -m)"
case "$UNAME_ARCH" in
  x86_64)
    FLUTTER_ARCH_DIR="x64"
    APPIMAGE_ARCH="x86_64"
    ;;
  aarch64|arm64)
    FLUTTER_ARCH_DIR="arm64"
    APPIMAGE_ARCH="aarch64"
    ;;
  *)
    echo "Unsupported architecture: $UNAME_ARCH" >&2
    exit 1
    ;;
esac

BUNDLE_DIR="${1:-${ROOT_DIR}/build/linux/${FLUTTER_ARCH_DIR}/release/bundle}"
OUT_APPIMAGE="${2:-${ROOT_DIR}/dist/Ensemble-${APPIMAGE_ARCH}.AppImage}"

if [[ ! -x "${BUNDLE_DIR}/ensemble_client" ]]; then
  echo "Missing Linux release bundle at ${BUNDLE_DIR}. Run 'flutter build linux --release' first." >&2
  exit 1
fi

APPIMAGETOOL_BIN="${APPIMAGETOOL:-}"
if [[ -z "$APPIMAGETOOL_BIN" ]]; then
  if command -v appimagetool >/dev/null 2>&1; then
    APPIMAGETOOL_BIN="$(command -v appimagetool)"
  elif [[ -x "/tmp/appimagetool-${APPIMAGE_ARCH}.AppImage" ]]; then
    APPIMAGETOOL_BIN="/tmp/appimagetool-${APPIMAGE_ARCH}.AppImage"
  else
    APPIMAGETOOL_BIN="/tmp/appimagetool-${APPIMAGE_ARCH}.AppImage"
    echo "Downloading appimagetool (${APPIMAGE_ARCH})..."
    curl -fsSL -L -o "$APPIMAGETOOL_BIN" \
      "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-${APPIMAGE_ARCH}.AppImage"
    chmod +x "$APPIMAGETOOL_BIN"
  fi
fi

APPDIR="$(mktemp -d "${TMPDIR:-/tmp}/ensemble-appdir.XXXXXX")"
trap 'rm -rf "$APPDIR"' EXIT

mkdir -p \
  "${APPDIR}/usr/bin" \
  "${APPDIR}/usr/share/applications" \
  "${APPDIR}/usr/share/icons/hicolor/scalable/apps" \
  "${APPDIR}/usr/share/icons/hicolor/128x128/apps" \
  "${APPDIR}/usr/share/icons/hicolor/256x256/apps" \
  "${APPDIR}/usr/share/icons/hicolor/512x512/apps" \
  "$(dirname "$OUT_APPIMAGE")"

cp -a "${BUNDLE_DIR}/." "${APPDIR}/usr/bin/"
chmod +x "${APPDIR}/usr/bin/ensemble_client"

cp "${ROOT_DIR}/assets/icon.svg" \
  "${APPDIR}/usr/share/icons/hicolor/scalable/apps/ensemble.svg"
cp "${ROOT_DIR}/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" \
  "${APPDIR}/usr/share/icons/hicolor/128x128/apps/ensemble.png"
cp "${ROOT_DIR}/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" \
  "${APPDIR}/usr/share/icons/hicolor/256x256/apps/ensemble.png"
cp "${ROOT_DIR}/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png" \
  "${APPDIR}/usr/share/icons/hicolor/512x512/apps/ensemble.png"

cp "${APPDIR}/usr/share/icons/hicolor/256x256/apps/ensemble.png" "${APPDIR}/ensemble.png"
ln -sf ensemble.png "${APPDIR}/.DirIcon"

cat > "${APPDIR}/dev.ensemble.ensemble_client.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Ensemble
GenericName=AI Agent Client
Comment=Native client for Ensemble AI agents
Exec=ensemble_client %U
Icon=ensemble
Terminal=false
Categories=Utility;
StartupWMClass=dev.ensemble.ensemble_client
EOF
cp "${APPDIR}/dev.ensemble.ensemble_client.desktop" \
  "${APPDIR}/usr/share/applications/dev.ensemble.ensemble_client.desktop"

if command -v desktop-file-validate >/dev/null 2>&1; then
  desktop-file-validate "${APPDIR}/dev.ensemble.ensemble_client.desktop"
fi

cat > "${APPDIR}/AppRun" <<'EOF'
#!/bin/sh
set -eu
SELF=$(readlink -f "$0")
HERE=${SELF%/*}
export PATH="${HERE}/usr/bin:${PATH}"
export LD_LIBRARY_PATH="${HERE}/usr/bin/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
export XDG_DATA_DIRS="${HERE}/usr/share${XDG_DATA_DIRS:+:${XDG_DATA_DIRS}}"
exec "${HERE}/usr/bin/ensemble_client" "$@"
EOF
chmod 0755 "${APPDIR}/AppRun"
chmod -R a+rX "$APPDIR"
chmod 0755 "$APPDIR" "${APPDIR}/AppRun" "${APPDIR}/usr/bin/ensemble_client"

export ARCH="$APPIMAGE_ARCH"
if [[ "$APPIMAGETOOL_BIN" == *.AppImage ]]; then
  "$APPIMAGETOOL_BIN" --appimage-extract-and-run --no-appstream "$APPDIR" "$OUT_APPIMAGE"
else
  "$APPIMAGETOOL_BIN" --no-appstream "$APPDIR" "$OUT_APPIMAGE"
fi

chmod +x "$OUT_APPIMAGE"
echo "Built AppImage: $OUT_APPIMAGE ($(du -h "$OUT_APPIMAGE" | cut -f1))"
