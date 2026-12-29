#!/bin/bash
# Builds Freeport with Xcode. Needs XcodeGen, and Config/Local.xcconfig with your developer team for signed builds.
# Usage: build.sh [--install] | build.sh --local | build.sh --test | build.sh --screenshots | build.sh --release [BUILD_SETTING=VALUE ...]
# --local needs no developer account. --release signs with Developer ID, has Apple notarize the apps and writes build/Freeport.dmg, which people
# download, build/Freeport.zip, which installed copies update from, and build/Catapult.zip for copies that still have the former name.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
mkdir -p build/Freeport.iconset build/tools

# macOS remembers every copy of an app that it sees, and could then open one of these at login instead of the one in
# Applications.
forget_copies() {
	find "$root/build/xcode.noindex" "$root/build/release.noindex" \( -name Freeport.app -o -name Catapult.app \) -type d -prune \
		-exec /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u {} \; >/dev/null 2>&1 || true
}
# Bash 3.2 would report success after an unset variable, so the script says itself that it got to its end.
finished=
trap 'code=$?; forget_copies; [[ $code != 0 || -n $finished ]] || code=1; exit $code' EXIT

if [[ ${1:-} == --screenshots ]]; then
	xcodegen generate --quiet
	xcodebuild build -quiet -project Freeport.xcodeproj -scheme Freeport -configuration Release \
		-destination "platform=macOS,arch=arm64" -derivedDataPath build/xcode.noindex CODE_SIGNING_ALLOWED=NO
	products=build/xcode.noindex/Build/Products/Release
	swiftc -swift-version 6 -target arm64-apple-macos14.0 -I "$products" -L "$products" -lFreeportCore -o build/tools/screenshot \
		Sources/Freeport/{FooterIcons,Logo,LogoMotion,PanelView,Portal,PortalView,Shortcut,Transfer}.swift scripts/screenshot/*.swift
	build/tools/screenshot docs
	finished=1
	exit
fi

swiftc -swift-version 6 -parse-as-library -o build/tools/icon Sources/Freeport/Logo.swift scripts/icon.swift
build/tools/icon build/Freeport.iconset
iconutil -c icns build/Freeport.iconset -o build/Freeport.icns
xcodegen generate --quiet

if [[ ${1:-} == --test ]]; then
	results=build/tests.xcresult
	rm -rf "$results"
	if ! xcodebuild test -quiet -project Freeport.xcodeproj -scheme Tests -destination "platform=macOS,arch=arm64" -derivedDataPath build/xcode.noindex \
		-resultBundlePath "$results"; then
		# xcodebuild may list no name at all, and never says why: the result bundle does.
		xcrun xcresulttool get test-results summary --path "$results" 2>/dev/null | python3 -I -c '
import json, sys
failures = json.load(sys.stdin).get("testFailures", [])
for failure in failures:
    print("FAILED %s: %s" % (failure.get("testIdentifierString") or failure.get("testName"), failure.get("failureText", "").strip()), file=sys.stderr)
if not failures:
    print("No test failed: the run itself broke. See the log above.", file=sys.stderr)
' || echo "The results could not be read: $results" >&2
		exit 1
	fi
	finished=1
	exit
fi

if [[ ${1:-} == --release ]]; then
	[[ -z $(git status --porcelain) ]] || { echo "Commit your changes first: a release is built from a commit." >&2; exit 1; }
	last=$(git tag -l 'v*' --sort=-v:refname | head -1)
	number() { sed -n 's/.*CURRENT_PROJECT_VERSION: "\([0-9]*\)".*/\1/p'; }
	build=$(number < project.yml)
	[[ -z $last || $build -gt $(git show "$last:project.yml" | number) ]] ||
		{ echo "CURRENT_PROJECT_VERSION must be higher than in $last." >&2; exit 1; }
	out=build/release.noindex
	rm -rf "$out" build/Freeport.{zip,dmg} build/Catapult.zip
	mkdir -p "$out"
	settings=("${@:2}")
	read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }
	uuid() { dwarfdump --uuid "$1" | awk '{ print $2 }'; }

	# Builds an app, has Apple notarize it and writes build/<name>.zip. The app itself stays in $out/<name>.
	release() {
		local name=$1 archive=$out/$1.xcarchive app key symbols
		app=$archive/Products/Applications/$name.app
		xcodebuild archive -quiet -project Freeport.xcodeproj -scheme "$name" -configuration Release \
			-destination "generic/platform=macOS" -derivedDataPath build/xcode.noindex -archivePath "$archive" \
			-allowProvisioningUpdates ${settings[@]+"${settings[@]}"}
		for key in FreeportTeam FreeportUpdateRepository; do
			[[ -n $(read_plist "$app" "$key") ]] || { echo "$key is empty, so this build could never update itself." >&2; exit 1; }
		done
		# Without these a crash report cannot be read. No build removes them, and they are not in the repository.
		symbols=build/symbols/$(read_plist "$app" CFBundleShortVersionString)-$build
		mkdir -p "$symbols"
		rm -rf "$symbols/$name.app.dSYM"
		ditto "$archive/dSYMs/$name.app.dSYM" "$symbols/$name.app.dSYM"
		[[ $(uuid "$symbols/$name.app.dSYM") == "$(uuid "$app/Contents/MacOS/$name")" ]] || { echo "The symbols do not belong to this build." >&2; exit 1; }
		xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist Config/Export/ExportOptions.plist \
			-exportPath "$out/upload-$name" -allowProvisioningUpdates
		echo "$name is uploaded. Waiting for Apple's check…"
		local try
		for try in $(seq 1 60); do
			! xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/$name" >/dev/null 2>&1 || break
			[[ $try != 60 ]] || { echo "Apple has not approved $name yet. See Xcode → Window → Organizer." >&2; exit 1; }
			sleep 20
		done
		# Without the ticket a Mac that is offline could not check it.
		xcrun stapler validate -q "$out/$name/$name.app"
		# Without resource forks: other unzip tools would turn them into extra files that break the signature.
		ditto -c -k --norsrc --keepParent "$out/$name/$name.app" "$out/$name.zip"
		unzip -q "$out/$name.zip" -d "$out/unzipped-$name"
		codesign --verify --deep --strict -R="notarized" "$out/unzipped-$name/$name.app" || { echo "The signature does not survive unzip." >&2; exit 1; }
		diff -r "$out/$name/$name.app" "$out/unzipped-$name/$name.app" >&2
		mv "$out/$name.zip" "build/$name.zip"
	}

	release Freeport
	# Catapult holds the released file itself. The project takes it in only when it is there.
	xcodegen generate --quiet
	release Catapult
	held=$out/unzipped-Catapult/Catapult.app
	same() { [[ $1 == "$2" ]] || { rm -f build/{Freeport,Catapult}.zip; echo "$3" >&2; exit 1; }; }
	same "$(shasum -a 256 < "$held/Contents/Resources/Freeport.zip")" "$(shasum -a 256 < build/Freeport.zip)" "Catapult holds another Freeport.zip."
	for key in CFBundleShortVersionString CFBundleVersion; do
		same "$(read_plist "$held" $key)" "$(read_plist "$out/unzipped-Freeport/Freeport.app" $key)" "Freeport and Catapult have different versions."
	done
	scripts/dmg/dmg.sh "$out/Freeport/Freeport.app" build/Freeport.dmg
	# macOS may notice a new copy only after the end of this script, too late to forget it.
	rm -r "$out"/{Freeport,Catapult,unzipped-Freeport,unzipped-Catapult}
	echo "Ready: build/Freeport.zip, build/Freeport.dmg and build/Catapult.zip. A release needs all three."
	finished=1
	exit
fi

signing=(-allowProvisioningUpdates)
[[ " $* " != *" --local "* ]] || signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
xcodebuild build -quiet -project Freeport.xcodeproj -scheme Freeport -configuration Release \
	-destination "platform=macOS,arch=arm64" -derivedDataPath build/xcode.noindex "${signing[@]}"
app=build/xcode.noindex/Build/Products/Release/Freeport.app
echo "Built: $app"

if [[ " $* " == *" --install "* ]]; then
	ditto "$app" /Applications/Freeport.app
	echo "Installed: /Applications/Freeport.app"
fi
finished=1
