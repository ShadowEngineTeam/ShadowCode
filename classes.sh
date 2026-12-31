#!/bin/bash
# Makes the classes.zip of Shadow Engine without building the game. Run it in the engine's folder, after installing its libraries.
# ANDROID_HOME has to be the Android SDK.
set -e
HXML=export/release/android/haxe/release.hxml
ZIP=export/release/android/bin/app/src/main/assets/classes.zip

# Haxe only needs the folders, and the files that go into the program
if [ -z "$(ls -A assets)" ]; then
	git clone --quiet --depth 1 --filter=blob:none --no-checkout "$(git config -f .gitmodules submodule.assets.url)" assets
	git -C assets ls-tree -rd --name-only HEAD | (cd assets && xargs -d '\n' mkdir -p)
	git -C assets checkout --quiet HEAD -- embed fonts funkin_resources/fonts
fi
if [ -z "$(ls -A art)" ]; then
	git clone --quiet --depth 1 --filter=blob:none --no-checkout "$(git config -f .gitmodules submodule.art.url)" art
	git -C art checkout --quiet HEAD -- icons
fi

# Lime checks for these, but nothing is compiled with them
haxelib run lime config ANDROID_SDK "$ANDROID_HOME"
haxelib run lime config ANDROID_NDK_ROOT "${ANDROID_NDK_ROOT:-$PWD}"
haxelib run lime config JAVA_HOME "${JAVA_HOME:-$PWD}"
haxelib run lime config ANDROID_SETUP true

haxelib run lime update android
haxe "$HXML" -D android -D HXCPP_ARM64 -D HXCPP_ANDROID_PLATFORM=26 -D PLATFORM=android-26 -D no-compilation
cp "$ZIP" classes.zip
