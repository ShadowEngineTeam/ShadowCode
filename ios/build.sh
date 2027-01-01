#!/bin/bash
# Makes export/ShadowCode.ipa from what build-ios-arm64.hxml compiled: ios/build.sh [version] [build number]
set -e
cd "$(dirname "$0")/.."
APP=export/ios-app/Payload/ShadowCode.app
rm -rf export/ios-app export/ShadowCode.ipa
mkdir -p "$APP"

xcrun --sdk iphoneos clang++ -target arm64-apple-ios15.0 -std=c++17 -O2 -fobjc-arc ios/Main.mm \
	export/ios-arm64/ShadowCode.iphoneos-arm64.a native/libhaxe/lib/iPhone/libhaxe.iphoneos-arm64.a \
	-framework UIKit -framework WebKit -framework UniformTypeIdentifiers -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework CoreServices -framework Security \
	-dead_strip -o "$APP/ShadowCode"

sed -e "s/VERSION/${1:-1.1.2}/" -e "s/>BUILD</>${2:-1}</" ios/Info.plist > "$APP/Info.plist"
cp ios/AppIcon*.png "$APP/"
if [ -f classes.zip ]; then cp classes.zip "$APP/"; fi
xcrun strip -x "$APP/ShadowCode"
# Not a real signature, what installs it makes its own
ldid -S "$APP/ShadowCode"
(cd export/ios-app && zip -qr ../ShadowCode.ipa Payload)
echo "Made export/ShadowCode.ipa"
