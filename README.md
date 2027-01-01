# Shadow Code
An implementation of the Monaco Editor (using [monaco-vscode-api](https://github.com/CodinGame/monaco-vscode-api)) into a webview with functionality for the [Haxe Language Server](https://github.com/vshaxe/haxe-language-server) and local workspaces.

# Building The Client
The editor is written in TypeScript because that's what Monaco Editor uses.
It's source can be found in the [client](https://github.com/ShadowEngineTeam/ShadowCode-Client/tree/main/) subbmodule.
It uses Vite Build so you need to have npm installed to build it.

```bash
cd client
npm install
npm run build
```

The output will automatically overwrite the compiled source in the [shadowcode](https://github.com/ShadowEngineTeam/ShadowCode/tree/main/shadowcode) folder which is embedded into the compiled haxe binary and loaded through the webview.

# Building & Bundling The Haxe Language Server

Haxe Language Server is written in Haxe (wow) then compiled to nodejs.

## Building
I have no fucking clue how to build that shit it always gave me errors so I just copied the language server from the vscode extension :pray:

But generally it should be like this:

First clone the repository

```bash
git clone https://github.com/vshaxe/haxe-language-server
cd haxe-language-server
```

Then create a newrepo inside of it so the libraries aren't downloaded globally but inside of a local `.haxelib` folder using:
```bash
haxelib newrepo
```

Then install the libraries using the state file:
```bash
haxelib state load install.hxml
```

Then finally run the build
```bash
haxe build.hxml
```

If it compiled for you then congrats the output should supposedly be in `haxe-language-server/bin/server.js` relative to the build.hxml. Move it to `client/src/haxe/server/server.js` and build the client again.

It was made for nodejs, but the client runs it in a web worker. `client/src/haxe/server/node.ts` replaces the parts of nodejs it uses, so a newer server might need more of them.

# Building The App
It's just a haxe C++ app so just make sure you have haxe, hxcpp and the target's required compiling stuff

The native externs require the C++ libs' submodules:
```bash
git submodule update --init
```

Then install [libhxcpp](https://github.com/ShadowEngineTeam/libhxcpp), [hxwebview](https://github.com/ShadowEngineTeam/hxwebview), and the libraries that check scripts, [ShadowScript](https://github.com/ShadowEngineTeam/ShadowScript) and [hxluau](https://github.com/ShadowEngineTeam/hxluau), in a local repository:
```bash
haxelib newrepo
haxelib git hxcpp https://github.com/ShadowEngineTeam/libhxcpp
haxelib git hxwebview https://github.com/ShadowEngineTeam/hxwebview
haxelib git SScript https://github.com/ShadowEngineTeam/ShadowScript --skip-dependencies
haxelib git hxluau https://github.com/ShadowEngineTeam/hxluau --skip-dependencies
```

## Haxe Inside Of The App
With [libhaxe](https://github.com/ShadowEngineTeam/haxe) in `native/libhaxe`, mods are built without having Haxe installed. Its CI makes an artifact called `libhaxe`, unpack it in there. The folders are named like the ones of lime's ndlls:

```
native/libhaxe/lib/Linux64/libhaxe.a
native/libhaxe/lib/Windows64/haxe.lib (MSVC)
native/libhaxe/lib/Windows64/libhaxe.a (MinGW)
native/libhaxe/lib/MacArm64/libhaxe.a
```

It has to be built with the same version of Haxe, 4.3.7. Without the file for the platform, the installed Haxe is used.

Then just run the build commad:
## Windows

```bash
haxe build-win-x64.hxml
```

The exe will be found in `./export/win/ShadowCode.exe`. Haxe has to be installed too, unless it was built with libhaxe

The engine starts it with the project, the folder of the mod to build into, and the `classes.zip` that comes with the engine. To start it yourself, pass them:

```bash
./export/win/ShadowCode.exe projects/mymod --mod mods/mymod --stubs classes.zip
```

A project has its code in `source`, starting with `Main.hx`. Files in `assets` get copied to the mod. A `build.hxml` is only needed for macros and defines. See `cppia-template` for an example.

## Android
The app is in `android`, it shows the same editor with a layout for phones. It needs `libhaxe-64.a` and `libhaxe-v7.a` in `native/libhaxe/lib/Android`, phones have no Haxe that could be used instead.

With `ANDROID_NDK_ROOT` set:

```bash
haxe build-android-arm64.hxml
haxe build-android-armv7.hxml
cd android
./gradlew assembleRelease -Pkeystore=/path/to/folder
```

The folder of the keystore has a `key.keystore` and a `keystore.json`, like the one of Shadow Engine. Both apps need the same key, they share their user id to access the same files.

Shadow Engine opens it with `shadowcode://open?project=/path/to/project&mod=/path/to/mod&game=package.of.the.game`. The `classes.zip` is taken from the assets of that game. To use the apps without the game, put a `classes.zip` in this folder before building them. `classes.sh` makes one, it's run in the folder of Shadow Engine.

## iOS
The app is in `ios`, there's no Xcode project. It needs macOS with Xcode, `brew install ldid`, and `libhaxe.iphoneos-arm64.a` in `native/libhaxe/lib/iPhone`.

```bash
haxe build-ios-arm64.hxml
ios/build.sh
```

The output is `export/ShadowCode.ipa`, which isn't signed.

Apps can't use the files of each other there. The first time, it asks for the folder of Shadow Engine, which the game shares in the Files app. The game copies `classes.zip` to `shadowcode` in that folder and opens the same address as on Android.

## Web
The page has all of Shadow Code itself, compiled to WebAssembly. There's no server, terminal or other programs, and Git only works without the internet. It needs [Emscripten](https://emscripten.org) 7.0.1, like `libhaxe.a` in `native/libhaxe/lib/Emscripten`.

```bash
haxe build-web.hxml
cd client
npm ci
npm run web
cd ..
cp export/web/ShadowCode.js export/web/ShadowCode.wasm export/web/site
```

Put `export/web/site` as `shadowcode` next to the web version of Shadow Engine, together with its `classes.zip`. Both have to be on the same website to share their files. `shadowcode/?mod=mymod` opens a mod.

## Linux
GTK 3 and WebKitGTK 4.1 are required, on Ubuntu 24.04:
```bash
sudo apt install g++ libgtk-3-dev libwebkit2gtk-4.1-dev
```

```bash
haxe build-linux-x64.hxml
```

The output would be at `./export/linux/ShadowCode`.
`build-linux-arm64.hxml` and `build-linux-armv7.hxml` are available for other architectures

`libgtk-3-0t64` and `libwebkit2gtk-4.1-0` are enough to just run the editor. But Alerts and file dialogs need `zenity` or `kdialog` to show up

## OSX
Only requires xcode to be installed

```bash
haxe build-mac-arm64.hxml
```

The output would be at `./export/mac/ShadowCode`.
`build-mac-x64.hxml` is available for intel macs

# Extensions
## Other engines

Shadow Code can know the functions, callbacks and classes of any FNF engine that is built with Lime, like the forks of Psych Engine, Codename Engine and V-Slice:

1. Put the `shadowcode` folder of Shadow Engine (`ShadowCode-Engine-Folder.zip` in the releases) next to the `Project.xml` or `project.hxp` of that engine, and install its libraries. Haxe 4.2 or newer works
2. Run `haxe shadowcode/make.hxml` there. It only reads the code and doesn't change anything
3. In Shadow Code, use the command `Shadow Code: Choose Engine (classes.zip)` with `shadowcode/classes.zip`

Everyone who gets the zip can use it, without the source code. Compiled mods (CPPIA) can only be built for Shadow Engine.

Source Control is the Git extension of VS Code with [libgit2](https://libgit2.org), so nobody has to install git and it works on phones. `native/git` answers the commands that the extension uses, `npm run git` in `client` updates the extension. GitHub gets the account of the editor, SSH addresses of it are used over https. Hooks, signed commits, SSH keys and Git LFS need a real git on a computer: set `git.path` to it.

Extensions for VS Code come from [Open VSX](https://open-vsx.org), or from a `.vsix` file. There's no nodejs, but `client/src/node` has most of what extensions need from it. They can also start their own files, like a language server. On computers they can start other programs too. `.node` files, servers and connections other than http(s) don't work. The ones for Haxe can't be installed, `client/src/workbench/defaults.ts` has the list.
