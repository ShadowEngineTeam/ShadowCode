package;

import haxe.Exception;
import haxe.io.Path;
import utils.Util;
import monaco.MonacoLoader;
import project.Project;
import utils.SingleInstance;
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
		final folder:Null<String> = getArgument(null);
		if (folder == null)
		{
			Util.showError('Shadow Code', 'No project path was provided.');
			return;
		}

		if (!Util.isDirectory(folder))
		{
			Util.showError('Shadow Code', 'No project was found at: $folder');
			return;
		}

		final serve:Bool = Sys.args().contains('--serve');
		if (!serve && SingleInstance.checkOther(folder))
			return;

		final project:Project = new Project(folder, getArgument('--mod'), getArgument('--stubs'));
		try
		{
			project.open();
		}
		catch (e:Exception)
		{
			Util.showError('Shadow Code', 'The project could not be prepared: ${e.message}');
			return;
		}

		if (serve)
			MonacoLoader.serve(project);
		else
			MonacoLoader.load(true, project);
	}

	/**
	 * The path after an option, or the one that isn't after any. The engine starts us with:
	 *
	 * `Main projects/mymod --mod mods/mymod --stubs cppia.zip`
	 */
	private static function getArgument(option:Null<String>):Null<String>
	{
		var last:Null<String> = null;
		for (arg in Sys.args())
		{
			if (arg.startsWith('--'))
			{
				last = arg == '--serve' ? null : arg;
				continue;
			}

			if (last == option)
				return Path.removeTrailingSlashes(Path.normalize(FileSystem.absolutePath(arg)));

			last = null;
		}

		return null;
	}
}
