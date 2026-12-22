package monaco;

import haxe.Exception;
import languageServer.HaxeLanguageServer;
import utils.Util;
import webview.WebView;
import haxe.atomic.AtomicBool;

using StringTools;

@:nullSafety
class MonacoLoader
{
	public static var webview:Null<WebView> = null;
	public static var running:AtomicBool = new AtomicBool(false);

	public static function load(debug:Bool = false, cwd:String, hxml:String, ?workspaceName:String):Void
	{
		MonacoServer.startServer('shadowcode');

		final webview:WebView = new WebView(debug);
		if (webview.getWindow() == null)
		{
			MonacoServer.closeServer();
			Util.showError('Shadow Code', 'Failed to Create The Editor\'s window.');
			return;
		}

		MonacoLoader.webview = webview;
		webview.setTitle('Shadow Code');
		webview.setSize(1280, 720, NONE);
		HaxeLanguageServer.init();
		FileSystemBridge.init(cwd);

		var loadArgs = '?cwd=$cwd&hxml=$hxml';
		if (workspaceName != null)
			loadArgs += '&name=$workspaceName';

		webview.navigate(MonacoServer.resolveAsset('src/index.html') + loadArgs);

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

	public static function cleanup(terminate:Bool = true):Void
	{
		if (!running.load())
			return;

		running.store(false);
		HaxeLanguageServer.exit();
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
