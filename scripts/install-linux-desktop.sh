#!/bin/sh
# Install a per-user Linux desktop launcher and the application icon.
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
DATA_HOME=${XDG_DATA_HOME:-"$HOME/.local/share"}
APP_DIR=$DATA_HOME/applications
ICON_DIR=$DATA_HOME/icons/hicolor/512x512/apps

[ -x "$TOP/oremo" ] || {
  echo "install-linux-desktop: $TOP/oremo is missing or not executable" >&2
  exit 1
}
[ -f "$TOP/icon.png" ] || {
  echo "install-linux-desktop: $TOP/icon.png is missing" >&2
  exit 1
}

mkdir -p "$APP_DIR" "$ICON_DIR"
install -m 644 "$TOP/icon.png" "$ICON_DIR/macaronoremo.png"

# Quote the executable path as one Desktop Entry Exec argument. Escape the
# characters that Desktop Entry reserves inside double-quoted arguments.
escape_exec_arg() {
  printf '%s' "$1" |
    sed -e 's/\\/\\\\/g' \
        -e 's/"/\\"/g' \
        -e 's/`/\\`/g' \
        -e 's/\$/\\$/g'
}
EXEC_PATH=$(escape_exec_arg "$TOP/oremo")

cat > "$APP_DIR/macaronoremo.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=MacaronOREMO
Comment=Voice recording and oto.ini generation
Exec="$EXEC_PATH"
Icon=macaronoremo
Terminal=false
Categories=AudioVideo;Audio;
StartupNotify=true
EOF
chmod 644 "$APP_DIR/macaronoremo.desktop"

echo "Installed $APP_DIR/macaronoremo.desktop"
echo "Installed $ICON_DIR/macaronoremo.png"
