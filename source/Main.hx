package;

import haxe.io.Path;
import utils.Util;
import monaco.MonacoLoader;
import sys.FileSystem;

using StringTools;

class Main
{
	public static function main()
	{
		Util.initCustomTrace();

		#if windows
		if (!Util.isWebView2Installed())
			Util.webView2Alert();
		#end

		Main.loadMonaco();
	}

	private static function loadMonaco():Void
	{
		var cwd:Null<String> = findProject();
		if (cwd == null)
		{
			Util.showError('Shadow Code', 'No project path was provided.');
			return;
		}

		if (!Util.isDirectory(cwd))
		{
			Util.showError('Shadow Code', 'No project was found at: $cwd');
			return;
		}

		var hxml:String = Path.join([cwd, 'build.hxml']);
		var name:String = Path.withoutDirectory(cwd);
		if (Sys.args().contains('--serve'))
		{
			MonacoLoader.serve(cwd, hxml, name);
			return;
		}

		MonacoLoader.load(true, cwd, hxml, name);
	}

	/**
	 * The mod's folder, given as an argument by the engine.
	 */
	private static function findProject():Null<String>
	{
		for (arg in Sys.args())
		{
			if (arg.startsWith('--'))
				continue;

			return Path.removeTrailingSlashes(FileSystem.absolutePath(arg));
		}

		return null;
	}
}
