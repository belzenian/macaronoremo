#!/bin/sh
# Build a self-contained MacaronOREMO.app (macOS).  Normally run by `make app`.
#
# Everything the program needs is copied INTO the bundle:
#   Contents/MacOS/OREMO          launcher (sets TCL_LIBRARY/TK_LIBRARY, starts the bundled wish)
#   Contents/MacOS/oremo-wish     Tcl/Tk 8.6 wish (Aqua), built by `make runtime`
#   Contents/Frameworks/          libtcl8.6.dylib, libtk8.6.dylib  (install names rewritten to be relative)
#   Contents/Resources/           source/, message/, tools/ (PortAudio is linked statically), lib/tcl8.6, lib/tk8.6,
#                                 guideBGM/, default reclists, manual/, Licenses/
# so the user installs nothing.  User data is never written inside the bundle: settings go to
# ~/Library/Application Support/OREMO, recordings and lists to ~/Documents/OREMO (see compat/platform.tcl).
#
# OREMO_APP_DRYRUN=1 only lays the files out (no install_name_tool / codesign); the Linux test suite uses it.
set -e
TOP=$(cd "$(dirname "$0")/.." && pwd)
APP=${APP:-$TOP/MacaronOREMO.app}
RT=$TOP/runtime
DRY=${OREMO_APP_DRYRUN:-}

for need in "$RT/bin/wish8.6" "$TOP/tools/oremo-player" "$TOP/tools/oremo-recorder" "$TOP/tools/oremo-dsp" "$TOP/tools/modifyPre"; do
  [ -x "$need" ] || { echo "make-app: $need is missing - run 'make' and 'make runtime' first" >&2; exit 1; }
done

echo "== laying out $APP"
rm -rf "$APP"
R=$APP/Contents/Resources
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$R/lib"

# ---- application files (read-only inside the bundle)
cp -R "$TOP/source" "$R/source"
rm -rf "$R/source/tools"                       # C sources of the helper programs: not needed at run time
for d in message guideBGM manual Licenses tools; do cp -R "$TOP/$d" "$R/$d"; done
cp "$TOP/icon.png" "$R/icon.png"
cp "$TOP/Icon.icns" "$R/Icon.icns"
if [ -f "$TOP/result/OREMO-comment.txt" ]; then
  mkdir -p "$R/result"
  cp "$TOP/result/OREMO-comment.txt" "$R/result/OREMO-comment.txt"
fi
for f in "$TOP"/reclist*.txt "$TOP/typelist.txt" "$TOP/oremo-setting.ini" "$TOP/README-english.txt" \
         "$TOP/README-japanese.txt" "$TOP/README-unix.md" "$TOP/PORTING-NOTES.md"; do
  [ -e "$f" ] && cp "$f" "$R/"
done

# ---- Tcl/Tk runtime
cp "$RT/bin/wish8.6" "$APP/Contents/MacOS/oremo-wish"
for f in "$RT"/lib/libtcl8.6.* "$RT"/lib/libtk8.6.*; do cp "$f" "$APP/Contents/Frameworks/"; done
cp -R "$RT/lib/tcl8.6" "$RT/lib/tk8.6" "$R/lib/"
[ -d "$RT/lib/tcl8" ] && cp -R "$RT/lib/tcl8" "$R/lib/"
rm -rf "$R/lib/tk8.6/demos"

# ---- launcher
cat > "$APP/Contents/MacOS/OREMO" <<'LAUNCH'
#!/bin/sh
# MacaronOREMO.app launcher: run the bundled Tcl/Tk with the bundled application.
DIR=$(cd "$(dirname "$0")" && pwd)
RES=$DIR/../Resources
export TCL_LIBRARY=$RES/lib/tcl8.6
export TK_LIBRARY=$RES/lib/tk8.6
# Finder/LaunchServices may pass a "-psn_..." argument; Tk does not need it
first=1
for a in "$@"; do
  [ $first = 1 ] && { set --; first=0; }
  case "$a" in -psn_*) ;; *) set -- "$@" "$a" ;; esac
done
exec "$DIR/oremo-wish" "$RES/source/oremo-boot.tcl" "$@"
LAUNCH
chmod +x "$APP/Contents/MacOS/OREMO"

# ---- Info.plist  (NSRequiresAquaSystemAppearance: light appearance only, no dark mode)
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>               <string>MacaronOREMO</string>
  <key>CFBundleDisplayName</key>        <string>MacaronOREMO</string>
  <key>CFBundleIconFile</key>           <string>Icon.icns</string>
  <key>CFBundleIdentifier</key>         <string>jp.oremo.app</string>
  <key>CFBundleExecutable</key>         <string>OREMO</string>
  <key>CFBundlePackageType</key>        <string>APPL</string>
  <key>CFBundleShortVersionString</key> <string>3.0</string>
  <key>CFBundleVersion</key>            <string>3.0.190106</string>
  <key>LSMinimumSystemVersion</key>     <string>10.13</string>
  <key>NSHighResolutionCapable</key>    <true/>
  <key>NSRequiresAquaSystemAppearance</key> <true/>
  <key>NSMicrophoneUsageDescription</key>   <string>OREMO records your voice to create voicebanks.</string>
  <key>LSApplicationCategoryType</key>  <string>public.app-category.music</string>
</dict>
</plist>
PLIST

if [ -n "$DRY" ]; then echo "== dry run: layout only"; exit 0; fi

# ---- make the Tcl/Tk libraries relative to the bundle
echo "== relocating libraries"
FW=$APP/Contents/Frameworks
retarget() {   # point every libtcl/libtk reference of $1 at the copy in Contents/Frameworks
  f=$1
  otool -L "$f" | awk 'NR>1 {print $1}' | grep -E '/lib(tcl|tk)8\.6\.dylib$' | while read -r dep; do
    install_name_tool -change "$dep" "@executable_path/../Frameworks/$(basename "$dep")" "$f"
  done
}
for lib in "$FW"/*.dylib; do install_name_tool -id "@executable_path/../Frameworks/$(basename "$lib")" "$lib"; retarget "$lib"; done
retarget "$APP/Contents/MacOS/oremo-wish"

# ---- nothing may still depend on a library outside the system or the bundle (this is what makes it
#      self-contained: no Homebrew / MacPorts / ActiveTcl copy of Tcl, Tk or PortAudio is used)
echo "== checking dependencies"
bad=0
for f in "$APP/Contents/MacOS/oremo-wish" "$FW"/*.dylib "$R"/tools/*; do
  [ -f "$f" ] || continue
  out=$(otool -L "$f" 2>/dev/null | awk 'NR>1 {print $1}' | grep -vE '^(/usr/lib/|/System/Library/|@executable_path/)' || true)
  if [ -n "$out" ]; then echo "  $(basename "$f") still needs:" >&2; echo "$out" | sed 's/^/      /' >&2; bad=1; fi
done
[ "$bad" = 0 ] || { echo "make-app: the bundle would depend on libraries outside it - not finished" >&2; exit 1; }

# ---- ad-hoc code signature (required on Apple Silicon after install_name_tool changed the binaries)
echo "== signing (ad hoc)"
for f in "$R"/tools/* "$FW"/*.dylib "$APP/Contents/MacOS/oremo-wish"; do codesign --force --sign - "$f" >/dev/null 2>&1 || true; done
codesign --force --deep --sign - "$APP"
echo "== done: $APP"
echo "   Settings:   ~/Library/Application Support/OREMO"
echo "   Recordings: ~/Documents/OREMO (default)"
