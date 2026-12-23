package monaco;

import bridge.Bridge;
import bridge.FileHandlers;
import files.FileWatcher;
import haxe.Exception;
import languageServer.HaxeRunner;
import utils.Util;
import webview.WebView;
import window.WindowFrame;
import haxe.atomic.AtomicBool;

using StringTools;

@:nullSafety
class MonacoLoader
{
	public static var webview:Null<WebView> = null;
	public static var running:AtomicBool = new AtomicBool(false);

	public static inline final CLIENT_FOLDER:String = 'shadowcode';

	public static function load(debug:Bool = false, cwd:String, hxml:String, ?workspaceName:String):Void
	{
		registerHandlers(cwd, hxml, workspaceName);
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

	/**
	 * Start the client without a webview.
	 * Useful for running the editor on your own browser
	 */
	public static function serve(cwd:String, hxml:String, ?workspaceName:String):Void
	{
		registerHandlers(cwd, hxml, workspaceName);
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

	private static function registerHandlers(cwd:String, hxml:String, workspaceName:Null<String>):Void
	{
		final userData:String = Util.getUserDataFolder();
		Bridge.register('app.info', (_, _) -> {
			protocol: Bridge.PROTOCOL_VERSION,
			platform: Sys.systemName(),
			root: cwd,
			userData: userData,
			hxml: hxml,
			name: workspaceName
		});
		FileHandlers.register([cwd, userData]);
		FileWatcher.start(cwd);
		HaxeRunner.registerHandlers(cwd);
		WindowFrame.registerHandlers();
	}

	public static function cleanup(terminate:Bool = true):Void
	{
		if (!running.load())
			return;

		running.store(false);
		HaxeRunner.stop();
		MonacoServer.closeServer();

		if (webview != null)
		{
			if (terminate)
				webview.terminate();
			webview.destroy();
			webview = null;
		}
	}
}
