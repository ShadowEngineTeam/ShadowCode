package project;

import bridge.Bridge;
import bridge.BridgeError;
import haxe.Exception;
import haxe.Json;
import haxe.io.Bytes;
import haxe.io.BytesInput;
import haxe.io.Path;
import haxe.zip.Entry;
import haxe.zip.Reader;
import sys.FileSystem;
import sys.io.File;
import utils.Util;

using StringTools;

/**
 * Extensions that were installed from a file. Also ones from the store that are for Node, the others are loaded from there.
 */
@:nullSafety
class ExtensionFiles
{
	/**
	 * Where the client finds them.
	 */
	public static inline final PATH:String = '/extensions/';

	/**
	 * What's for the editor in a .vsix, the rest is for the store.
	 */
	static inline final CONTENT:String = 'extension/';

	public static var folder(get, never):String;

	static function get_folder():String
	{
		return Path.join([Util.getUserDataFolder(), 'User', 'extensions']);
	}

	public static function registerHandlers():Void
	{
		Bridge.register('extensions.list', (_, _) -> list());
		Bridge.register('extensions.unpack', (_, body) -> unpack(body));
	}

	static function list():Array<{name:String, files:Array<String>}>
	{
		if (!FileSystem.exists(folder))
			return [];

		return [for (name in FileSystem.readDirectory(folder)) if (FileSystem.isDirectory(Path.join([folder, name]))) {name: name, files: findFiles(name)}];
	}

	static function findFiles(name:String, parent:String = ''):Array<String>
	{
		final found:Array<String> = [];
		for (file in FileSystem.readDirectory(Path.join([folder, name, parent])))
		{
			final path:String = parent == '' ? file : '$parent/$file';
			if (FileSystem.isDirectory(Path.join([folder, name, path])))
				for (inside in findFiles(name, path))
					found.push(inside);
			else
				found.push(path);
		}

		return found;
	}

	static function unpack(vsix:Null<Bytes>):{name:String, files:Array<String>}
	{
		final files:Map<String, Entry> = [];
		try
		{
			if (vsix != null)
				for (entry in new Reader(new BytesInput(vsix)).read())
					if (entry.fileName.startsWith(CONTENT) && !entry.fileName.endsWith('/'))
						files.set(entry.fileName.substr(CONTENT.length), entry);
		}
		catch (e:Exception)
		{
			throw new BridgeError('Internal', 'The file is damaged or not an extension.');
		}

		final manifestFile:Null<Entry> = files['package.json'];
		if (manifestFile == null)
			throw new BridgeError('Internal', 'The file is not an extension.');

		final manifest:Dynamic = Json.parse(read(manifestFile).toString());
		final name:String = '${manifest.publisher}.${manifest.name}-${manifest.version}'.toLowerCase();
		// They come from the internet and could point anywhere
		if (!~/^[a-z0-9][a-z0-9._+-]*$/.match(name))
			throw new BridgeError('InvalidPath', 'The extension has an invalid name.');
		for (path in files.keys())
			if (path.contains('\\') || path.contains(':') || path.split('/').contains('..'))
				throw new BridgeError('InvalidPath', 'The extension has a file with an invalid path.');

		for (path => entry in files)
		{
			final target:String = Path.join([folder, name, path]);
			FileSystem.createDirectory(Path.directory(target));
			File.saveBytes(target, read(entry));
		}

		return {name: name, files: [for (path in files.keys()) path]};
	}

	static function read(entry:Entry):Bytes
	{
		return Reader.unzip(entry) ?? Bytes.alloc(0);
	}
}
