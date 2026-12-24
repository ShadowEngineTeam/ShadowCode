package project;

import bridge.FileHandlers;
import haxe.Exception;
import haxe.Json;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import utils.Util;

using StringTools;

/**
 * What a file and its copy looked like after copying it.
 */
typedef CopiedFile =
{
	var source:String;
	var copy:String;
}

/**
 * Copies a project's assets to the mod. Never the other way, and it leaves alone what was added or edited in the mod.
 */
@:nullSafety
class Assets
{
	/**
	 * @param list Where to remember which files were copied
	 * @return Messages about the files that weren't copied
	 */
	public static function copy(from:String, to:String, list:String):Array<String>
	{
		// Without the folder every copy would count as deleted
		if (!Util.isDirectory(from))
			return [];

		final messages:Array<String> = [];
		final copied:Map<String, CopiedFile> = readList(list);
		final files:Array<String> = findFiles(from, '');
		for (file in files)
		{
			try
			{
				if (!copyFile(Path.join([from, file]), Path.join([to, file]), file, copied))
					messages.push('$file was also changed in the mod\'s folder, so it was not replaced.');
			}
			catch (e:Exception)
			{
				messages.push('Could not copy $file: ${e.message}');
			}
		}

		for (file in [for (file in copied.keys()) file])
		{
			if (files.contains(file))
				continue;

			deleteCopy(to, file, copied.get(file));
			copied.remove(file);
		}

		FileSystem.createDirectory(Path.directory(list));
		File.saveContent(list, Json.stringify([for (file => info in copied) {file: file, source: info.source, copy: info.copy}], '\t'));

		return messages;
	}

	/**
	 * @return False if the copy has changes that would be lost
	 */
	static function copyFile(source:String, copy:String, file:String, copied:Map<String, CopiedFile>):Bool
	{
		final last:Null<CopiedFile> = copied.get(file);
		final exists:Bool = FileSystem.exists(copy);
		final sourceState:String = getState(source);
		if (exists && last != null && last.source == sourceState)
			return true;

		if (exists && (last == null || last.copy != getState(copy)))
		{
			if (File.getBytes(source).compare(File.getBytes(copy)) != 0)
				return false;
		}
		else
		{
			FileSystem.createDirectory(Path.directory(copy));
			File.copy(source, copy);
		}

		copied.set(file, {source: sourceState, copy: getState(copy)});

		return true;
	}

	static function deleteCopy(folder:String, file:String, last:Null<CopiedFile>):Void
	{
		final path:String = Path.join([folder, file]);
		if (last == null || !FileSystem.exists(path) || getState(path) != last.copy)
			return;

		FileSystem.deleteFile(path);

		var parent:String = Path.directory(file);
		while (parent != '' && FileSystem.readDirectory(Path.join([folder, parent])).length == 0)
		{
			FileSystem.deleteDirectory(Path.join([folder, parent]));
			parent = Path.directory(parent);
		}
	}

	public static function findFiles(folder:String, parent:String):Array<String>
	{
		final files:Array<String> = [];
		for (name in FileSystem.readDirectory(Path.join([folder, parent])))
		{
			// Like .DS_Store
			if (name.startsWith('.'))
				continue;

			final file:String = parent == '' ? name : '$parent/$name';
			if (FileSystem.isDirectory(Path.join([folder, file])))
				for (inside in findFiles(folder, file))
					files.push(inside);
			else
				files.push(file);
		}

		return files;
	}

	static function getState(path:String):String
	{
		return '${FileSystem.stat(path).size} ${FileHandlers.getModifiedTime(path)}';
	}

	static function readList(path:String):Map<String, CopiedFile>
	{
		final copied:Map<String, CopiedFile> = [];
		if (!FileSystem.exists(path))
			return copied;

		try
		{
			final entries:Array<{file:String, source:String, copy:String}> = Json.parse(File.getContent(path));
			for (entry in entries)
				copied.set(entry.file, {source: entry.source, copy: entry.copy});
		}
		catch (e:Exception)
		{
			trace('Could not read $path: ${e.message}');
		}

		return copied;
	}
}
