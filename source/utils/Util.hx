package utils;

#if !macro
import cpp.ConstCharStar;
import cpp.vm.Gc;
#if !mobile
import native.TinyFileDialogs;
#end
#end
import haxe.io.Path;
import haxe.macro.Expr.ExprOf;
import sys.FileSystem;

using StringTools;

@:nullSafety
#if windows
@:cppInclude('WebView2.h')
#else
@:cppInclude('sys/stat.h')
#end
class Util
{
	public static function isDirectory(path:String):Bool
	{
		return FileSystem.exists(path) && FileSystem.isDirectory(path);
	}

	public static function initCustomTrace():Void
	{
		#if (desktop && sys && !no_console)
		haxe.Log.trace = function(v:Dynamic, ?infos:haxe.PosInfos):Void
		{
			if (infos == null)
				return;
			
			var str = haxe.Log.formatOutput(v, infos);
			try
			{
				Sys.stdout().writeString(str + '\n');
				Sys.stdout().flush();
			}
			catch (e)
			{
			}
		};
		#end
	}

	public static function showError(title:String, message:String):Void
	{
		trace('$title: $message');
		#if !macro
		showAlert(title, message, 'ok', 'error');
		#end
	}

	#if (mobile && !macro)
	/**
	 * Only for messages, there's nothing to answer with.
	 */
	public static function showAlert(title:String, message:String, buttons:String, icon:String):Bool
	{
		tellApp('message', message);

		return true;
	}

	/**
	 * The app that shows the editor waits for this file.
	 */
	public static function tellApp(type:String, text:String):Void
	{
		#if emscripten
		bridge.Page.tell(type, text);
		#else
		final file:Null<String> = Sys.getEnv('SHADOW_CODE_STATUS');
		if (file == null)
			return;

		// Renamed once it's complete, so it never reads half of it
		sys.io.File.saveContent('$file.new', '$type\n$text');
		FileSystem.rename('$file.new', file);
		#end
	}
	#elseif !macro
	public static function showAlert(title:String, message:String, buttons:String, icon:String):Bool
	{
		final text:ConstCharStar = message.replace("'", '’').replace('"', '”').replace('`', '’');
		final caption:ConstCharStar = title;
		final type:ConstCharStar = buttons;
		final iconType:ConstCharStar = icon;

		Gc.enterGCFreeZone();
		final answer:Int = TinyFileDialogs.messageBox(caption, text, type, iconType, 1);
		Gc.exitGCFreeZone();

		return answer == 1;
	}
	#end

	/**
	 * Where settings and backups of unsaved files are kept.
	 */
	public static function getUserDataFolder():String
	{
		final home:Null<String> = Sys.getEnv(#if windows 'APPDATA' #elseif ios 'SHADOW_CODE_HOME' #else 'HOME' #end);

		if (home == null)
			throw 'Could not find the user folder';

		#if windows
		final directory = 'ShadowCode';
		#elseif mac
		final directory = 'Library/Application Support/ShadowCode';
		#else
		final directory = '.config/ShadowCode';
		#end

		final folder:String = Path.join([home, directory]);
		FileSystem.createDirectory(folder);
		#if !(windows || macro)
		// It has logins
		final path:ConstCharStar = folder;
		untyped __cpp__('chmod({0}, 0700)', path);
		#end

		return folder;
	}

	/**
	 * For files that can be made again at any time.
	 */
	public static function getCacheFolder():String
	{
		#if emscripten
		// In memory, that's a lot faster than the files the browser keeps
		final folder:String = '/tmp/ShadowCode';
		FileSystem.createDirectory(folder);

		return folder;
		#end
		final home:Null<String> = Sys.getEnv(#if windows 'LOCALAPPDATA' #elseif ios 'SHADOW_CODE_HOME' #else 'HOME' #end);
		if (home == null)
			throw 'Could not find the cache folder';

		final folder:String = Path.join([
			Path.normalize(home),
			#if windows 'ShadowCode' #elseif mac 'Library/Caches/ShadowCode' #else '.cache/ShadowCode' #end
		]);
		FileSystem.createDirectory(folder);

		return folder;
	}

	public static function applyBackslashes(path:String, force:Bool = false):String
	{
		if (#if windows true #else force #end)
			path = path.replace('/', '\\');

		return path;
	}

	public static macro function getDefine(name:String):ExprOf<Null<String>>
	{
		return macro $v{haxe.macro.Context.definedValue(name)};
	}

	#if (windows && !macro)
	@:functionCode('
	LPWSTR version = NULL;
	bool installed = SUCCEEDED(GetAvailableCoreWebView2BrowserVersionString(NULL, &version)) && version;
	CoTaskMemFree(version);
	return installed;
	')
	public static function isWebView2Installed():Bool
	{
		return false;
	}

	public static function webView2Alert():Void
	{
		final message:String = 'This application requires the Microsoft Edge WebView2 Runtime, which is not installed on your system.\n\nDownload it now?';
		if (showAlert('WebView2 Runtime Required', message, 'yesno', 'warning'))
			Sys.command('start', ['', 'https://go.microsoft.com/fwlink/p/?LinkId=2124703']);

		Sys.exit(0);
	}
	#end
}
