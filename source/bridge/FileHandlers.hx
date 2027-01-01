package bridge;

import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.Path;
import cpp.ConstCharStar;
import cpp.vm.Gc;
import native.StdFilesystem;
#if !mobile
import cpp.StdString;
import native.Trash;
#end
import sys.FileSystem;
import sys.io.File;

using StringTools;

/**
 * File access for the client. Paths are absolute.
 * Everything can be read, but only the open folder, our own data and what the user chose can be changed.
 */
@:nullSafety
class FileHandlers
{
	static var writableFolders:Array<String> = [];

	public static function register(folders:Array<String>):Void
	{
		writableFolders = [for (folder in folders) comparable(folder)];

		Bridge.register('fs.stat', (params, _) -> stat(getPath(params)));
		Bridge.register('fs.readDir', (params, _) -> readDir(getPath(params)));
		Bridge.register('fs.readFile', (params, _) -> readFile(getPath(params)));
		Bridge.register('fs.writeFile', (params, body) -> writeFile(getWritablePath(params), params.create, params.overwrite, body));
		Bridge.register('fs.createFolder', (params, _) -> createFolder(getWritablePath(params)));
		Bridge.register('fs.rename', (params, _) -> rename(getWritablePath(params), getWritablePath({path: params.newPath}), params.overwrite));
		Bridge.register('fs.delete', (params, _) -> delete(getWritablePath(params), params.recursive, params.useTrash));
	}

	/**
	 * For files that the user chose somewhere else.
	 */
	public static function allow(path:String):Void
	{
		writableFolders = writableFolders.concat([comparable(path)]);
	}

	static function stat(path:String):Dynamic
	{
		requireExisting(path);

		final isDirectory:Bool = FileSystem.isDirectory(path);

		return {
			type: isDirectory ? 'directory' : 'file',
			size: isDirectory ? 0 : FileSystem.stat(path).size,
			mtime: getModifiedTime(path),
			readonly: !isWritable(path)
		};
	}

	static function readDir(path:String):Dynamic
	{
		requireExisting(path);
		if (!FileSystem.isDirectory(path))
			throw new BridgeError('NotADirectory', 'Not a folder: $path');

		final entries:Array<{name:String, type:String}> = [];
		for (name in FileSystem.readDirectory(path))
		{
			final full:String = Path.join([path, name]);
			// Broken links and files deleted in the meantime
			if (!FileSystem.exists(full))
				continue;

			entries.push({name: name, type: FileSystem.isDirectory(full) ? 'directory' : 'file'});
		}

		return entries;
	}

	static function readFile(path:String):Bytes
	{
		requireExisting(path);
		if (FileSystem.isDirectory(path))
			throw new BridgeError('IsADirectory', 'Is a folder: $path');

		try
		{
			return File.getBytes(path);
		}
		catch (e:Exception)
		{
			throw new BridgeError('NoPermissions', 'Could not read $path: ${e.message}');
		}
	}

	/**
	 * In milliseconds. `FileSystem.stat` only has seconds, too rough to notice every outside change.
	 */
	public static function getModifiedTime(path:String):Float
	{
		final seconds:Float = FileSystem.stat(path).mtime.getTime();
		final precise:Float = StdFilesystem.getModifiedTime(StdFilesystem.path(path), StdErrorCode.create());

		// C++ counts from a different year on every system, but always a whole number of seconds apart
		return seconds + (precise % 1000 + 1000) % 1000;
	}

	static function writeFile(path:String, create:Bool, overwrite:Bool, content:Null<Bytes>):Dynamic
	{
		if (content == null)
			throw new BridgeError('Internal', 'Nothing to write to $path');

		if (FileSystem.exists(path))
		{
			if (FileSystem.isDirectory(path))
				throw new BridgeError('IsADirectory', 'Is a folder: $path');
			if (!overwrite)
				throw new BridgeError('Exists', 'Already exists: $path');
		}
		else if (!create)
			throw new BridgeError('NotFound', 'Not found: $path');

		save(path, content);
		#if emscripten
		// The game notices a changed file then
		if (path.contains('/mods/'))
			Page.tell('built', path);
		#end

		return null;
	}

	/**
	 * Files are emptied before they're written, so what was in there comes back when the disk is full.
	 */
	static function save(path:String, content:Bytes):Void
	{
		var old:Null<Bytes> = null;
		attempt('write', path, () ->
		{
			if (FileSystem.exists(path))
			{
				old = File.getBytes(path);
				// Fails when that isn't allowed, without emptying it
				File.append(path).close();
			}
		});

		var problem:Null<String> = null;
		try
			File.saveBytes(path, content)
		catch (e:Exception)
			problem = e.message;

		final isThere:Bool = FileSystem.exists(path);
		// Small ones fail without an error
		if (problem == null && isThere && FileSystem.stat(path).size == content.length)
			return;
		if (!isThere)
			throw new BridgeError('NoPermissions', 'Could not write $path: $problem');

		if (old != null)
			File.saveBytes(path, old);
		else
			FileSystem.deleteFile(path);
		throw new BridgeError('NoSpace', 'Could not write $path, the disk is full');
	}

	static function createFolder(path:String):Dynamic
	{
		if (FileSystem.exists(path) && !FileSystem.isDirectory(path))
			throw new BridgeError('Exists', 'Already exists: $path');

		attempt('create', path, () -> createFolders(path));

		return null;
	}

	/**
	 * `FileSystem.createDirectory` fails when another request creates one of the folders at the same time.
	 */
	static function createFolders(path:String):Void
	{
		if (FileSystem.exists(path))
			return;

		final parent:String = Path.directory(path);
		if (parent.length > 0 && parent != path)
			createFolders(parent);

		try
		{
			FileSystem.createDirectory(path);
		}
		catch (e:Exception)
		{
			if (!FileSystem.exists(path))
				throw e;
		}
	}

	static function rename(path:String, newPath:String, overwrite:Bool):Dynamic
	{
		requireExisting(path);

		// Changing only the case of a name finds the same file on Windows
		if (FileSystem.exists(newPath) && comparable(path) != comparable(newPath))
		{
			if (!overwrite)
				throw new BridgeError('Exists', 'Already exists: $newPath');
			delete(newPath, true, false);
		}

		attempt('rename', path, () -> FileSystem.rename(path, newPath));

		return null;
	}

	static function delete(path:String, recursive:Bool, useTrash:Bool):Dynamic
	{
		if (writableFolders.contains(comparable(path)))
			throw new BridgeError('NoPermissions', 'Can\'t delete the open folder');

		if (useTrash)
			moveToTrash(path);
		else
			deleteNow(path, recursive);

		return null;
	}

	static function moveToTrash(path:String):Void
	{
		requireExisting(path);

		#if mobile
		// Phones don't have one for apps
		deleteNow(path, true);
		#else
		final target:ConstCharStar = path;
		Gc.enterGCFreeZone();
		final problem:StdString = Trash.move(target);
		Gc.exitGCFreeZone();

		if (problem.size() > 0)
			throw new BridgeError('NoPermissions', 'Could not move $path to the trash: ${problem.toString()}');
		#end
	}

	static function deleteNow(path:String, recursive:Bool):Void
	{
		final error:StdErrorCode = StdErrorCode.create();
		final target:StdPath = StdFilesystem.path(path);

		Gc.enterGCFreeZone();
		final count:Int = recursive ? StdFilesystem.removeAll(target, error) : (StdFilesystem.remove(target, error) ? 1 : 0);
		Gc.exitGCFreeZone();

		if (error.value() != 0)
			throw new BridgeError('NoPermissions', 'Could not delete $path (error ${error.value()})');
		if (count == 0)
			throw new BridgeError('NotFound', 'Not found: $path');
	}

	static function attempt(action:String, path:String, job:Void->Void):Void
	{
		try
		{
			job();
		}
		catch (e:Exception)
		{
			throw new BridgeError('NoPermissions', 'Could not $action $path: ${e.message}');
		}
	}

	static function requireExisting(path:String):Void
	{
		if (!FileSystem.exists(path))
			throw new BridgeError('NotFound', 'Not found: $path');
	}

	static function getPath(params:Dynamic):String
	{
		final path:Null<String> = params == null ? null : params.path;
		if (path == null || !Path.isAbsolute(path))
			throw new BridgeError('InvalidPath', 'Not an absolute path: $path');

		return path;
	}

	static function getWritablePath(params:Dynamic):String
	{
		final path:String = getPath(params);
		if (!isWritable(path))
			throw new BridgeError('NoPermissions', 'Outside of the open folder: $path');

		return path;
	}

	static function isWritable(path:String):Bool
	{
		final path:String = comparable(path);
		for (folder in writableFolders)
			if (path == folder || path.startsWith(folder + '/'))
				return true;

		return false;
	}

	static function comparable(path:String):String
	{
		final path:String = Path.removeTrailingSlashes(Path.normalize(path));

		return #if windows path.toLowerCase() #else path #end;
	}
}
