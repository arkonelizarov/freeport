#!/bin/bash
# Packs an app into the disk image people download: they open it and drag the app to Applications.
# The same for every Superdone app; only the app's name and icon differ. Uses only what macOS and Xcode have.
# Usage: dmg.sh [--sign <Developer ID Application identity>] <Name.app> <Name.dmg>
# Have Apple notarize the app before. A signed image can then be notarized too; without --sign it is not signed.
set -euo pipefail
identity=
if [[ ${1:-} == --sign ]]; then
	identity=${2:?Usage: dmg.sh --sign <identity> <Name.app> <Name.dmg>}
	shift 2
fi
here=$(cd "$(dirname "$0")" && pwd)
app=${1:?Usage: dmg.sh [--sign <identity>] <Name.app> <Name.dmg>}
out=${2:?Usage: dmg.sh [--sign <identity>] <Name.app> <Name.dmg>}
app=${app%/}
bundle=$(basename "$app")
name=${bundle%.app}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

codesign --verify --deep --strict "$app"
if [[ -e "/Volumes/$name" ]]; then
	echo "Eject $name in Finder first: the image needs that name." >&2
	exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/dmg.XXXXXX")
mv "$work" "$work.noindex"
work=$work.noindex
disk=
mount=/Volumes/$name
# Stopped while the image was being attached, the script doesn't know its disk yet, but macOS does.
attached() {
	hdiutil info 2>/dev/null | awk -v work="$(basename "$work")" '
		/^image-path/ { mine = index($0, work) }
		mine && /^\/dev\// { print $1; exit }'
}
eject() {
	[[ -n $disk ]] || disk=$(attached)
	[[ -n $disk ]] || return 0
	# macOS may know only the copy in Applications.
	"$lsregister" -u "$mount/$bundle" >/dev/null 2>&1 || true
	for _ in 1 2 3 4 5; do
		if hdiutil detach "$disk" -quiet 2>/dev/null; then
			disk=
			return 0
		fi
		sleep 1
	done
	hdiutil detach "$disk" -force -quiet || { echo "Could not eject $mount. Eject it in Finder." >&2; return 1; }
	disk=
}
trap 'code=$?; eject || true; rm -rf "$work"; exit $code' EXIT
trap 'exit 1' INT TERM HUP

# -nobrowse keeps the volume out of Finder, so no window opens here.
attach() {
	local report
	report=$(hdiutil attach "$1" -nobrowse -noautoopen "${@:2}")
	disk=$(awk '/^\/dev\// { print $1; exit }' <<<"$report")
	mount=$(sed -n 's|.*\(/Volumes/.*\)$|\1|p' <<<"$report" | head -1)
	[[ $mount == "/Volumes/$name" ]] || { echo "Mounted at \"$mount\" instead of /Volumes/$name." >&2; exit 1; }
}

swiftc -swift-version 6 -o "$work/layout" "$here/layout.swift"
size=$(($(du -sm "$app" | cut -f1) * 11 / 10 + 20))
hdiutil create -quiet -size "${size}m" -fs HFS+ -volname "$name" "$work/draft.dmg"
attach "$work/draft.dmg"
ditto --noqtn "$app" "$mount/$bundle"
ln -s /Applications "$mount/Applications"
mkdir "$mount/.background"
cp "$here/background.tiff" "$mount/.background/background.tiff"
icon=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$app/Contents/Info.plist")
cp "$app/Contents/Resources/${icon%.icns}.icns" "$mount/.VolumeIcon.icns"
"$work/layout" "$mount" "$bundle"
rm -rf "$mount/.fseventsd" "$mount/.Trashes"
eject

hdiutil convert -quiet "$work/draft.dmg" -format ULFO -o "$work/ready.dmg"
hdiutil verify -quiet "$work/ready.dmg"
attach "$work/ready.dmg" -readonly
codesign --verify --deep --strict "$mount/$bundle"
diff -r "$app" "$mount/$bundle"
eject
if [[ -n $identity ]]; then
	codesign --sign "$identity" --timestamp "$work/ready.dmg"
	codesign --verify --strict "$work/ready.dmg"
fi
mv -f "$work/ready.dmg" "$out"
echo "Ready: $out"
if [[ -n $identity ]]; then
	echo "The image is signed. Notarize it and staple the ticket next."
else
	echo "The image is not signed. The app inside is."
fi
