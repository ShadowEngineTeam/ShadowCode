package macros;

#if macro
import haxe.crypto.Crc32;
import haxe.ds.List;
import haxe.io.Bytes;
import haxe.io.Path;
import haxe.macro.Compiler;
import haxe.macro.Context;
import haxe.zip.Entry;
import haxe.zip.Tools;
import haxe.zip.Writer;
import sys.FileSystem;
import sys.io.File;

/**
 * Puts Haxe in the app when native/libhaxe has it for the platform, with the standard library that it compiles mods with.
 */
class LibHaxeMacro
{
	static final VERSION:String = '4.3.7';

	/**
	 * Mods can't be compiled for these.
	 */
	static final SKIPPED:Array<String> = ['cs', 'flash', 'hl', 'java', 'js', 'jvm', 'lua', 'neko', 'php', 'python'];

	public static function build():Void
	{
		final library:String = getLibrary();
		if (Context.defined('display'))
			return;

		if (!FileSystem.exists(library))
		{
			// Phones can't have Haxe installed
			if (Context.defined('mobile'))
				Context.fatalError('$library is missing, see "Haxe Inside Of The App" in README.md.', Context.currentPos());

			return;
		}

		if (Context.definedValue('haxe') != VERSION)
			Context.fatalError('libhaxe is Haxe $VERSION, build Shadow Code with the same version.', Context.currentPos());

		Compiler.define('LIBHAXE', FileSystem.absolutePath(library));

		final folder:String = Path.directory(Context.resolvePath('StdTypes.hx'));
		final entries:List<Entry> = new List();
		for (file in FileSystem.readDirectory(folder))
		{
			if (!SKIPPED.contains(file))
				add(entries, folder, file);
		}

		final output:haxe.io.BytesOutput = new haxe.io.BytesOutput();
		new Writer(output).write(entries);
		Context.addResource('std.zip', output.getBytes());
	}

	/**
	 * The folders are named like the ones of lime's ndlls.
	 */
	static function getLibrary():String
	{
		if (Context.defined('emscripten'))
			return 'native/libhaxe/lib/Emscripten/libhaxe.a';
		if (Context.defined('android'))
			return 'native/libhaxe/lib/Android/libhaxe-${Context.defined('HXCPP_ARMV7') ? 'v7' : '64'}.a';
		if (Context.defined('ios'))
			return 'native/libhaxe/lib/iPhone/libhaxe.${Context.defined('iphonesim') ? 'iphonesim' : 'iphoneos'}-arm64.a';

		final system:String = Context.defined('windows') ? 'Windows' : Context.defined('mac') ? 'Mac' : 'Linux';
		final arch:String = Context.defined('HXCPP_ARM64') ? 'Arm64' : Context.defined('HXCPP_ARMV7') ? 'Arm' : Context.defined('HXCPP_M32') ? '' : '64';
		final file:String = system == 'Windows' && !Context.defined('mingw') ? 'haxe.lib' : 'libhaxe.a';

		return 'native/libhaxe/lib/$system$arch/$file';
	}

	static function add(entries:List<Entry>, folder:String, name:String):Void
	{
		final path:String = Path.join([folder, name]);
		if (FileSystem.isDirectory(path))
		{
			for (file in FileSystem.readDirectory(path))
				add(entries, folder, '$name/$file');

			return;
		}

		final content:Bytes = File.getBytes(path);
		final entry:Entry = {
			fileName: name,
			fileSize: content.length,
			fileTime: new Date(2020, 0, 1, 0, 0, 0),
			compressed: false,
			dataSize: content.length,
			data: content,
			crc32: Crc32.make(content)
		};
		Tools.compress(entry, 9);
		entries.add(entry);
	}
}
#end
