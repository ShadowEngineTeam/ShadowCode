package utils;

import bridge.Bridge;
#if !mobile
import haxe.Exception;
import haxe.Http;
import haxe.Json;
#end
import haxe.io.Path;
import monaco.MonacoServer;
import project.Project;
import sys.FileSystem;
import sys.io.File;

/**
 * Only one editor can be open at a time. It leaves its address in a file, where the next one looks for it.
 */
@:nullSafety
#if windows
@:cppInclude('windows.h')
#end
class SingleInstance
{
	/**
	 * The files that have our address.
	 */
	static var files:Array<String> = [];

	#if !mobile
	static inline final TIMEOUT:Float = 3;

	/**
	 * Focuses the editor that's already open if it has the same project, or asks to close it.
	 *
	 * @return Whether there is one.
	 */
	public static function checkOther(folder:String):Bool
	{
		final other:Dynamic = ask('app.info');
		if (other == null)
			return false;

		if (other.root != folder || !focus())
			Util.showAlert('Shadow Code', 'A Shadow Code instance is already running, please save your work and close it before opening a new one.', 'ok', 'warning');

		return true;
	}
	#end

	/**
	 * Has to be called after the server started.
	 */
	public static function register(project:Project):Void
	{
		files = [getFile(), project.getAddressFile()];
		for (file in files)
		{
			FileSystem.createDirectory(Path.directory(file));
			File.saveContent(file, getAddress());
		}
	}

	public static function unregister():Void
	{
		for (file in files)
		{
			if (FileSystem.exists(file) && File.getContent(file) == getAddress())
				FileSystem.deleteFile(file);
		}
	}

	#if !mobile
	static function focus():Bool
	{
		#if windows
		// Only the program in front can bring another one there, which is us while the game starts us
		untyped __cpp__('AllowSetForegroundWindow(ASFW_ANY)');
		#end
		final result:Dynamic = ask('window.focus');

		return result != null && result.focused;
	}

	/**
	 * Null when nothing answers, the file stays behind if the editor crashes.
	 */
	static function ask(method:String):Null<Dynamic>
	{
		final file:String = getFile();
		if (!FileSystem.exists(file))
			return null;

		var result:Null<Dynamic> = null;
		try
		{
			final http:Http = new Http(File.getContent(file));
			http.cnxTimeout = TIMEOUT;
			http.setPostData(Json.stringify({id: 1, method: method}));
			http.onData = (data) -> result = Json.parse(data).result;
			http.request(true);
		}
		catch (e:Exception)
		{
			trace('The last editor did not answer: ${e.message}');
		}

		return result;
	}
	#end

	static function getAddress():String
	{
		return MonacoServer.resolveAsset('${Bridge.REQUEST_PATH.substr(1)}?token=${Bridge.token}');
	}

	static function getFile():String
	{
		return Path.join([Util.getUserDataFolder(), 'instance']);
	}
}
