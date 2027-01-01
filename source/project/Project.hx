package project;

import bridge.Bridge;
import bridge.BridgeError;
import haxe.Exception;
import haxe.Timer;
import haxe.io.Path;
import languageServer.HaxeRunner;
import native.StdFilesystem;
import sys.FileSystem;
import sys.io.File;
import sys.thread.Mutex;
import utils.Util;

/**
 * The folder with a mod's code. Building it puts the result in the mod's own folder, which is what players get.
 *
 * It has the code in `source`, starting with `Main.hx`, and files for the mod in `assets`.
 * A `build.hxml` is only needed for macros and defines.
 */
@:nullSafety
class Project
{
	/**
	 * Our own files for this project.
	 */
	static inline final DATA_FOLDER:String = '.shadowcode';

	public final folder:String;
	public final name:String;

	/**
	 * Null when Shadow Code wasn't started by the engine.
	 */
	public final modFolder:Null<String>;

	public final stubs:Null<Stubs>;
	final building:Mutex = new Mutex();

	/**
	 * For when no folder is open, like in VS Code. The editor always needs one, so this is empty and never shown.
	 */
	public static function getEmptyFolder():String
	{
		final folder:String = Path.join([Util.getUserDataFolder(), 'empty']);
		FileSystem.createDirectory(folder);

		return folder;
	}

	public function new(folder:String, ?modFolder:String, ?stubsZip:String)
	{
		this.folder = folder;
		this.modFolder = modFolder;
		name = Path.withoutDirectory(modFolder ?? folder);
		stubs = stubsZip == null ? null : new Stubs(stubsZip);
	}

	public function hasFolder():Bool
	{
		return folder != getEmptyFolder();
	}

	public function registerHandlers():Void
	{
		Bridge.register('game.trace', (params, _) ->
		{
			Bridge.emit('game.trace', {text: params.text});

			return null;
		});
		Bridge.register('project.build', (_, _) -> build());
		Bridge.register('project.restoreBackup', (_, _) -> restoreBackup());
	}

	/**
	 * Has our address while the project is open, the game sends the mod's traces to it.
	 */
	public function getAddressFile():String
	{
		return Path.join([folder, DATA_FOLDER, 'address']);
	}

	/**
	 * Gets everything ready before the editor opens.
	 */
	public function open():Void
	{
		stubs?.check();
		// Any other folder can be opened too, those aren't mods
		if (stubs != null && modFolder != null && !FileSystem.exists(Path.join([folder, 'source'])))
			copyTemplate(stubs.template);

		final modFolder:Null<String> = modFolder;
		if (modFolder == null)
			return;

		final file:String = getModuleFile(modFolder);
		if (FileSystem.exists(file))
		{
			FileSystem.createDirectory(Path.directory(getBackupFile()));
			File.copy(file, getBackupFile());
		}

		for (message in copyAssets(modFolder))
			trace(message);
	}

	function copyTemplate(template:String):Void
	{
		// Older engines don't come with one
		if (!Util.isDirectory(template))
			return;

		for (file in Assets.findFiles(template, ''))
		{
			final path:String = Path.join([folder, file]);
			if (FileSystem.exists(path))
				continue;

			FileSystem.createDirectory(Path.directory(path));
			File.copy(Path.join([template, file]), path);
		}
		FileSystem.createDirectory(Path.join([folder, 'assets']));
	}

	/**
	 * What Haxe needs to understand the project, for building and for the language server.
	 */
	public function getHaxeArguments(?output:String):Array<String>
	{
		final arguments:Array<String> = stubs == null ? [] : [stubs.hxml];
		// After the stubs, the last folder wins when two have the same class
		arguments.push('--class-path');
		arguments.push('source');
		if (modFolder != null)
			arguments.push('Main');
		if (FileSystem.exists(Path.join([folder, 'build.hxml'])))
			arguments.push('build.hxml');

		return arguments.concat(['--cppia', output ?? '$name.cppia']);
	}

	function build():Dynamic
	{
		final modFolder:Null<String> = modFolder;
		if (modFolder == null)
			throw new BridgeError('NotFound', 'No mod folder was provided, open the project from the engine.');
		if (stubs != null && !FileSystem.exists(stubs.classes))
			throw new BridgeError('NotFound', 'This engine can not use compiled mods.');

		building.acquire();
		try
		{
			final result:Dynamic = compile(modFolder);
			building.release();

			return result;
		}
		catch (e:Exception)
		{
			building.release();
			throw e;
		}
	}

	function compile(modFolder:String):Dynamic
	{
		final start:Float = Timer.stamp();
		stubs?.check();
		FileSystem.createDirectory(modFolder);

		// The game could load the file at any moment, so it's only replaced once it's complete
		final file:String = getModuleFile(modFolder);
		final newFile:String = '$file.new';
		final arguments:Array<String> = getHaxeArguments(newFile).concat(['-debug', '-D', 'message.reporting=classic']);
		final result:HaxeResult = HaxeRunner.run('haxe', arguments);
		final success:Bool = result.code == 0;
		final messages:Array<String> = success ? copyAssets(modFolder) : [];
		// The game loads the mod again when this changes, so everything else has to be there already
		if (success)
		{
			replace(newFile, file);
			#if emscripten
			bridge.Page.tell('built', file);
			#end
		}

		return {
			success: success,
			seconds: Timer.stamp() - start,
			output: result.output + result.errors,
			messages: messages
		};
	}

	function copyAssets(modFolder:String):Array<String>
	{
		return Assets.copy(Path.join([folder, 'assets']), modFolder, Path.join([folder, DATA_FOLDER, 'assets.json']));
	}

	/**
	 * Puts back the mod's code from before the editor was opened.
	 */
	function restoreBackup():Dynamic
	{
		final modFolder:Null<String> = modFolder;
		if (modFolder == null || !FileSystem.exists(getBackupFile()))
			throw new BridgeError('NotFound', 'There is no backup yet.');

		final file:String = getModuleFile(modFolder);
		File.copy(getBackupFile(), '$file.new');
		replace('$file.new', file);

		return null;
	}

	function getModuleFile(modFolder:String):String
	{
		return Path.join([modFolder, '$name.cppia']);
	}

	function getBackupFile():String
	{
		return Path.join([folder, DATA_FOLDER, 'backup', '$name.cppia']);
	}

	public static function replace(newFile:String, file:String):Void
	{
		final error:StdErrorCode = StdErrorCode.create();
		StdFilesystem.rename(StdFilesystem.path(newFile), StdFilesystem.path(file), error);
		if (error.value() != 0)
			throw new BridgeError('NoPermissions', 'Could not replace $file (error ${error.value()})');
	}
}
