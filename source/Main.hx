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
		#if emscripten
		// Before anything is written there
		bridge.Page.mountStorage();
		#end
		Util.initCustomTrace();

		#if windows
		if (!Util.isWebView2Installed())
			Util.webView2Alert();
		#end

		Main.loadMonaco();
	}

	private static function loadMonaco():Void
	{
		final folder:String = getArgument(null) ?? Project.getEmptyFolder();
		#if emscripten
		// The game can't tell us when it has made one
		FileSystem.createDirectory(folder);
		#end

		if (!Util.isDirectory(folder))
		{
			Util.showError('Shadow Code', 'No project was found at: $folder');
			return;
		}

		final serve:Bool = getArguments().contains('--serve');
		#if !mobile
		if (!serve && SingleInstance.checkOther(folder))
			return;
		#end

		final project:Project = new Project(folder, getArgument('--mod'), getStubs(getArgument('--mod')));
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
			MonacoLoader.load(#if !mobile true, #end project);
	}

	/**
	 * What the editor knows about the engine. Without the game nothing tells us where it is, but it can be next to the program.
	 *
	 * @param mod Only the game gives one, the engine that the user chose is for everything else.
	 */
	public static function getStubs(?mod:String):Null<String>
	{
		final chosen:String = getChosenEngine();
		if (mod == null && FileSystem.exists(chosen))
			return chosen;

		final given:Null<String> = getArgument('--stubs');
		if (given != null)
			return given;

		final path:String = Path.join([Path.directory(Sys.programPath()), 'classes.zip']);

		return FileSystem.exists(path) ? path : null;
	}

	public static function getChosenEngine():String
	{
		return Path.join([Util.getUserDataFolder(), 'classes.zip']);
	}

	/**
	 * The apps for phones put them in the environment, nothing can start those with arguments.
	 */
	private static function getArguments():Array<String>
	{
		#if mobile
		final arguments:Array<String> = [];
		for (name => option in ['SHADOW_CODE_PROJECT' => null, 'SHADOW_CODE_MOD' => '--mod', 'SHADOW_CODE_STUBS' => '--stubs'])
		{
			final value:Null<String> = Sys.getEnv(name);
			if (value == null || value == '')
				continue;
			if (option != null)
				arguments.push(option);
			arguments.push(value);
		}

		return arguments;
		#else
		return Sys.args();
		#end
	}

	/**
	 * The path after an option, or the one that isn't after any. The engine starts us with:
	 *
	 * `Main projects/mymod --mod mods/mymod --stubs classes.zip`
	 */
	public static function getArgument(option:Null<String>):Null<String>
	{
		var last:Null<String> = null;
		for (arg in getArguments())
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
