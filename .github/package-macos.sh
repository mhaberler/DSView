#!/bin/bash
# Turn a finished CMake build into a self-contained DSView.app inside a .dmg.
#
# usage: package-macos.sh <build-dir> <output-dir>
#
# Prints the path of the .dmg on the last line of stdout.
set -euo pipefail

build=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
src=$(cd "$(dirname "$0")/.." && pwd)
brew=$(brew --prefix)

app="$out/DSView.app"
contents="$app/Contents"
exe="$contents/MacOS/DSView"
rm -rf "$app"

# ---- bundle layout: DSView looks up its data in <exe dir>/../share
cmake --install "$build" --prefix "$contents" >&2
mv "$contents/bin" "$contents/MacOS"
mkdir -p "$contents/Resources" "$contents/PlugIns/platforms"
cp "$src/DSView.icns" "$contents/Resources/"

version=$("$exe" --version | awk '{print $2}')
min_macos=$(sw_vers -productVersion | cut -d. -f1).0 # Homebrew bottles target the build host's macOS

# PYTHONDONTWRITEBYTECODE: writing .pyc files into the bundle would break its signature
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>DSView</string>
	<key>CFBundleIconFile</key><string>DSView</string>
	<key>CFBundleIdentifier</key><string>com.dreamsourcelab.DSView</string>
	<key>CFBundleName</key><string>DSView</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$version</string>
	<key>LSMinimumSystemVersion</key><string>$min_macos</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>LSEnvironment</key>
	<dict><key>PYTHONDONTWRITEBYTECODE</key><string>1</string></dict>
</dict>
</plist>
PLIST

# ---- Qt and other dylibs. The offscreen plugin is for the smoke test below.
py_src=$(dirname "$(otool -L "$exe" | awk '/Python\.framework.*compat/ {print $1}')")
py_ver=$(basename "$py_src")
offscreen="$contents/PlugIns/platforms/libqoffscreen.dylib"
cp "$brew/share/qt/plugins/platforms/libqoffscreen.dylib" "$offscreen"
chmod u+w "$offscreen"
macdeployqt "$app" -executable="$offscreen" -libpath="$brew/lib" -no-codesign >&2
# macdeployqt keeps the Homebrew install name of libraries it found through @rpath,
# such as libbrotlicommon.
for lib in "$contents"/Frameworks/*.dylib; do
	install_name_tool -id "@executable_path/../Frameworks/$(basename "$lib")" "$lib"
done

# ---- Python: macdeployqt cannot parse Homebrew's versioned framework path (it logs
# an error and goes on), so copy the framework binary and standard library here.
py_fw="$contents/Frameworks/Python.framework"
py_dst="$py_fw/Versions/$py_ver"
py_lib="$py_dst/lib/python$py_ver"
rm -rf "$py_fw"
mkdir -p "$py_lib" "$py_dst/Resources"
cp "$py_src/Python" "$py_dst/"
cp "$py_src/Resources/Info.plist" "$py_dst/Resources/"
ln -s "$py_ver" "$py_fw/Versions/Current"
ln -s Versions/Current/Python "$py_fw/Python"
ln -s Versions/Current/Resources "$py_fw/Resources"
rsync -a \
	--exclude=/site-packages --exclude=/sitecustomize.py --exclude='/config-*' \
	--exclude=/test --exclude=/idlelib --exclude=/tkinter --exclude=/turtledemo \
	--exclude=/ensurepip --exclude='/lib-dynload/_test*' --exclude='/lib-dynload/xx*' \
	"$py_src/lib/python$py_ver/" "$py_lib/"
chmod -R u+w "$py_fw"
py_ref="@executable_path/../Frameworks/Python.framework/Versions/$py_ver/Python"
install_name_tool -id "$py_ref" "$py_dst/Python"
old_ref=$(otool -L "$exe" | awk '/Python\.framework.*compat/ {print $1}')
install_name_tool -change "$old_ref" "$py_ref" "$exe"
# Extension modules needing Homebrew libraries (_ssl, _sqlite3, _lzma, ...) are not
# used by the decoders; decimal and hashlib fall back to built-in implementations.
for so in "$py_lib"/lib-dynload/*.so; do
	if otool -L "$so" | tail -n +2 | grep "$brew" >/dev/null; then rm "$so"; fi
done

# ---- ad-hoc signature, innermost code first
find "$contents" -type f \( -name '*.so' -o -name '*.dylib' \) -print0 |
	xargs -0 codesign --force --sign - 2>/dev/null
for fw in "$contents"/Frameworks/*.framework; do codesign --force --sign - "$fw"; done
codesign --force --sign - "$app"

# ---- checks
codesign --verify --deep --strict "$app"

leaks=$(find "$contents" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 |
	xargs -0 otool -L 2>/dev/null | grep -E "^[[:space:]]+($brew|/usr/local)/" || true)
if [ -n "$leaks" ]; then
	echo "bundle still references non-system libraries:" >&2
	echo "$leaks" >&2
	exit 1
fi

# Run with Homebrew unreadable, to prove that the bundle is self-contained.
log=$(mktemp)
PYTHONDONTWRITEBYTECODE=1 QT_QPA_PLATFORM=offscreen sandbox-exec \
	-p "(version 1)(allow default)(deny file-read* (subpath \"$brew\"))" \
	"$exe" --loglevel 5 >"$log" 2>&1 &
pid=$!
for _ in $(seq 60); do
	if grep -q 'Switch to device "Demo Device" done' "$log" || ! kill -0 $pid 2>/dev/null; then break; fi
	sleep 0.5
done
sleep 2
if ! kill -0 $pid 2>/dev/null || ! grep -q 'Switch to device "Demo Device" done' "$log"; then
	echo "smoke test: DSView did not start" >&2
	cat "$log" >&2
	kill $pid 2>/dev/null || true
	exit 1
fi
kill $pid
wait $pid 2>/dev/null || true
cat "$log" >&2

# ---- disk image
stage=$(mktemp -d)
ditto "$app" "$stage/DSView.app"
ln -s /Applications "$stage/Applications"
dmg="$out/DSView-$version-macos-arm64.dmg"
hdiutil create -volname "DSView $version" -srcfolder "$stage" -format UDZO -ov "$dmg" >&2
rm -rf "$stage"
echo "$dmg"
