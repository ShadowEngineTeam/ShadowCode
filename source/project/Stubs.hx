package project;

import haxe.Exception;
import haxe.crypto.Crc32;
import haxe.io.Bytes;
import haxe.io.Path;
import haxe.zip.Entry;
import haxe.zip.Reader;
import sys.FileSystem;
import sys.io.File;
import sys.io.FileInput;
import utils.Util;

/**
 * What the engine's classes look like, for Haxe to compile mods without the engine's source.
 * The engine comes with them in a zip. Haxe needs real files, so they're unpacked outside of the project.
 */
@:nullSafety
class Stubs
{
	static inline final MAX_TRIES:Int = 20;

	/**
	 * Has every argument Haxe needs to use them.
	 */
	public final hxml:String;

	/**
	 * What a new project starts with.
	 */
	public final template:String;

	/**
	 * The functions that Lua and HScript can use. Older engines don't come with it.
	 */
	public final scripts:String;

	final zip:String;
	final folder:String;

	public function new(zip:String)
	{
		this.zip = zip;
		// Every installed engine gets its own, they can be different versions
		folder = Path.join([Util.getCacheFolder(), 'stubs', StringTools.hex(Crc32.make(Bytes.ofString(zip)), 8).toLowerCase()]);
		hxml = Path.join([folder, 'stubs.hxml']);
		template = Path.join([folder, 'template']);
		scripts = Path.join([folder, 'scripts.json']);
	}

	/**
	 * Brings back every file that's missing or was edited, and deletes the ones that aren't from the zip.
	 * The rest isn't written again, Haxe would have to read all of it again after that.
	 */
	public function check():Void
	{
		// Another editor can be doing the same right now, and Windows doesn't let both write a file
		for (i in 0...MAX_TRIES - 1)
		{
			try
			{
				update();

				return;
			}
			catch (e:Exception)
			{
				Sys.sleep(0.1 + Math.random() * 0.2);
			}
		}

		update();
	}

	function update():Void
	{
		final input:FileInput = File.read(zip);
		final entries:List<Entry> = new Reader(input).read();
		input.close();

		final names:Map<String, Bool> = ['stubs.hxml' => true];
		var version:String = '';
		for (entry in entries)
		{
			names.set(entry.fileName, true);

			final path:String = Path.join([folder, entry.fileName]);
			if (!isSame(path, entry))
				save(path, Reader.unzip(entry) ?? Bytes.alloc(0));
			if (entry.fileName == 'version.txt')
				version = File.getContent(path);
		}

		// The features of the engine, older ones don't have them
		final defines:String = Path.join([folder, 'defines.hxml']);
		final content:String = [
			'--class-path $folder/src',
			'-D dll_import=$folder/export_classes.info',
			// Without it, the language server refuses inline functions like the ones of iterators after a build
			"--macro haxe.macro.Compiler.addGlobalMetadata('', '@:runtime', true, false, true)",
			// Mods remember the engine they were made for
			'--resource $folder/version.txt@shadow_engine_version:$version',
			names.exists('defines.hxml') ? File.getContent(defines) : ''
		].join('\n');
		if (!FileSystem.exists(hxml) || File.getContent(hxml) != content)
			save(hxml, Bytes.ofString(content));

		deleteOthers('', names);
	}

	static function isSame(path:String, entry:Entry):Bool
	{
		return FileSystem.exists(path) && FileSystem.stat(path).size == entry.fileSize && Crc32.make(File.getBytes(path)) == entry.crc32;
	}

	static function save(path:String, content:Bytes):Void
	{
		FileSystem.createDirectory(Path.directory(path));
		// Replaced at once, so nothing reads half of it
		File.saveBytes('$path.new', content);
		Project.replace('$path.new', path);
	}

	function deleteOthers(parent:String, names:Map<String, Bool>):Void
	{
		for (file in FileSystem.readDirectory(Path.join([folder, parent])))
		{
			final name:String = parent == '' ? file : '$parent/$file';
			final path:String = Path.join([folder, name]);
			if (FileSystem.isDirectory(path))
				deleteOthers(name, names);
			else if (!names.exists(name))
				FileSystem.deleteFile(path);
		}
	}
}
