package monaco;

import bridge.Bridge;
import sys.FileSystem;
import sys.io.File;
import bridge.BridgeError;
import bridge.Documents;
import bridge.FileHandlers;
import files.FileWatcher;
import haxe.macro.Compiler;
import haxe.Exception;
import languageServer.HaxeRunner;
import haxe.io.Bytes;
import haxe.io.Path;
import scripts.ScriptChecker;
import project.ExtensionFiles;
import project.Programs;
import project.Project;
import project.Stubs;
import utils.SingleInstance;
import utils.Util;
#if !mobile
import utils.GitHubLogin;
import webview.WebView;
import window.FileDialogs;
import window.Terminals;
import window.WindowFrame;
#end
import haxe.atomic.AtomicBool;
#if emscripten
import bridge.Page;
#end

using StringTools;

@:nullSafety
class MonacoLoader
{
	#if !mobile
	public static var webview:Null<WebView> = null;
	#end
	public static var running:AtomicBool = new AtomicBool(false);

	public static inline final CLIENT_FOLDER:String = 'shadowcode';

	#if emscripten
	/**
	 * The page that loaded us has the editor already.
	 */
	public static function load(project:Project):Void
	{
		registerHandlers(project);
		running.store(true);
		Page.tell('ready', '');
		Bridge.servePage();
	}
	#elseif mobile
	static inline final PORT:Int = 47853;

	/**
	 * The app around it shows the page, it waits for the address in this file.
	 */
	public static function load(project:Project):Void
	{
		registerHandlers(project);
		try
		{
			// The same on every start, the browser only remembers what it prepared for the same address
			MonacoServer.startServer(CLIENT_FOLDER, PORT);
		}
		catch (e:Exception)
		{
			trace('Port $PORT is used by something else: ${e.message}');
			MonacoServer.startServer(CLIENT_FOLDER);
		}
		SingleInstance.register(project);
		running.store(true);
		Util.tellApp('url', getClientUrl());

		while (running.load())
			Sys.sleep(0.5);
	}
	#else
	public static function load(debug:Bool = false, project:Project):Void
	{
		registerHandlers(project);
		MonacoServer.startServer(CLIENT_FOLDER);

		final webview:WebView = new WebView(debug);
		if (webview.getWindow() == null)
		{
			MonacoServer.closeServer();
			Util.showError('Shadow Code', 'Failed to Create The Editor\'s window.');
			return;
		}

		MonacoLoader.webview = webview;
		webview.setTitle('Shadow Code');
		WindowFrame.init(webview, MonacoServer.getData('$CLIENT_FOLDER/icon.png'));
		webview.setSize(1280, 720, NONE);
		webview.navigate(getClientUrl());
		SingleInstance.register(project);

		running.store(true);
		try
		{
			webview.run();
		}
		catch (e:Exception)
		{
			trace('WebView Main Loop ran into an exception: ${e.stack}');
		}

		cleanup(false);
	}

	#end

	/**
	 * Start the client without a webview.
	 * Useful for running the editor on your own browser
	 */
	public static function serve(project:Project):Void
	{
		registerHandlers(project);
		MonacoServer.startServer(CLIENT_FOLDER);
		running.store(true);

		trace('Editor: ${getClientUrl()}');
		trace('With "npm run dev": ${MonacoServer.DEV_SERVER}/${getClientParams()}');

		while (running.load())
			Sys.sleep(0.1);
	}

	private static function getClientUrl():String
	{
		return MonacoServer.resolveAsset('index.html') + getClientParams();
	}

	private static function getClientParams():String
	{
		return '#port=${MonacoServer.serverPort}&token=${Bridge.token}';
	}

	/**
	 * The page reloads after this.
	 */
	private static function open(folder:String, mod:Null<String>):Dynamic
	{
		if (folder == '')
			folder = Project.getEmptyFolder();
		FileSystem.createDirectory(folder);
		if (!Util.isDirectory(folder))
			throw new BridgeError('NoPermissions', 'The folder can not be used: $folder');

		final project:Project = new Project(folder, mod, Main.getStubs(mod));
		// Fails here when nothing can be written
		FileSystem.createDirectory(Path.directory(project.getAddressFile()));
		project.open();
		HaxeRunner.stop();
		#if !mobile
		Terminals.stopAll();
		Programs.stopAll();
		#end
		SingleInstance.unregister();
		registerHandlers(project);
		SingleInstance.register(project);

		return null;
	}

	#if !mobile
	/**
	 * Asks here and not in the page, only the user can choose which folders the editor may change.
	 *
	 * @return Whether another one is open now.
	 */
	private static function chooseFolder():{opened:Bool}
	{
		final folder:Null<String> = FileDialogs.chooseFolder();
		if (folder == null)
			return {opened: false};

		// Shadow Engine has the code of mods/name in projects/name
		final parent:String = Path.directory(folder);
		final mod:String = Path.join([Path.directory(parent), 'mods', Path.withoutDirectory(folder)]);
		open(folder, Path.withoutDirectory(parent) == 'projects' && Util.isDirectory(Path.directory(mod)) ? mod : null);

		return {opened: true};
	}
	#end

	private static function registerHandlers(project:Project):Void
	{
		final userData:String = Util.getUserDataFolder();
		Bridge.register('app.info', (_, _) -> {
			protocol: Bridge.PROTOCOL_VERSION,
			// Only for what the editor does differently, like paths
			platform: #if (android || emscripten) 'Linux' #elseif ios 'Mac' #else Sys.systemName() #end,
			root: project.folder,
			userData: userData,
			haxeArguments: project.getHaxeArguments(),
			name: project.name,
			haxe: Compiler.getDefine('haxe'),
			scripts: project.stubs?.scripts,
			hasFolder: project.hasFolder()
		});
		final folders:Array<String> = [project.folder, userData];
		#if emscripten
		// The page shows it too, nothing else there can open it
		if (project.modFolder != null)
			folders.push(project.modFolder);
		#end
		FileHandlers.register(folders);
		#if !emscripten
		FileWatcher.start(project.folder);
		#end
		ExtensionFiles.registerHandlers();
		ScriptChecker.registerHandlers();
		HaxeRunner.registerHandlers(project.folder);
		project.registerHandlers();
		Bridge.register('engine.choose', (_, body) ->
		{
			final zip:Bytes = body ?? Bytes.alloc(0);
			Stubs.verify(zip);
			File.saveBytes(Main.getChosenEngine(), zip);
			try
			{
				return open(project.hasFolder() ? project.folder : '', null);
			}
			catch (e:Exception)
			{
				// Nothing would start with it anymore
				FileSystem.deleteFile(Main.getChosenEngine());
				throw e;
			}
		});
		Bridge.register('engine.reset', (_, _) ->
		{
			if (FileSystem.exists(Main.getChosenEngine()))
				FileSystem.deleteFile(Main.getChosenEngine());

			return open(project.hasFolder() ? project.folder : '', project.modFolder);
		});
		Programs.registerHandlers();
		#if mobile
		Bridge.register('window.state', (_, _) -> {customFrame: false, maximized: false});
		Bridge.register('window.focus', (_, _) -> {focused: false});
		Documents.registerHandlers();
		Bridge.register('fs.allow', (params, _) ->
		{
			FileHandlers.allow(params.path);

			return null;
		});
		Bridge.register('project.open', (params, _) -> open(params.folder, params.mod));
		#else
		WindowFrame.registerHandlers();
		FileDialogs.registerHandlers();
		Bridge.register('project.choose', (_, _) -> chooseFolder());
		GitHubLogin.registerHandlers();
		Terminals.registerHandlers();
		Bridge.register('project.close', (_, _) -> open('', null));
		#end
	}

	public static function cleanup(terminate:Bool = true):Void
	{
		if (!running.load())
			return;

		running.store(false);
		HaxeRunner.stop();
		#if !mobile
		Terminals.stopAll();
		Programs.stopAll();
		#end
		SingleInstance.unregister();
		MonacoServer.closeServer();

		#if !mobile
		if (webview != null)
		{
			if (terminate)
				webview.terminate();
			webview.destroy();
			webview = null;
		}
		#end
	}
}
