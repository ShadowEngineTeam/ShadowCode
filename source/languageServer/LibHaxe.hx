package languageServer;

#if LIBHAXE
import bridge.Bridge;
import bridge.BridgeError;
import haxe.Exception;
import haxe.Resource;
import haxe.crypto.Crc32;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import haxe.io.BytesInput;
import haxe.io.Path;
import haxe.zip.Reader;
import languageServer.HaxeRunner.HaxeResult;
import sys.FileSystem;
import sys.io.File;
import sys.thread.Deque;
import sys.thread.Mutex;
import sys.thread.Thread;
import utils.Util;

using StringTools;

/**
 * Haxe inside of the app, so nobody has to install it. Does the same as the program in `HaxeRunner`.
 */
@:nullSafety
@:buildXml('<include name="../../native/Build.xml" />')
@:cppInclude('libhaxe/HaxeThread.h')
class LibHaxe
{
	/**
	 * Haxe marks what isn't an error with it, and uses it for the lines in there too.
	 */
	static inline final OUTPUT_MARK:Int = 1;

	/**
	 * The last line when it failed.
	 */
	static final FAILED:String = String.fromCharCode(2);

	static final mutex:Mutex = new Mutex();
	static final requests:Deque<{id:Int, hxml:String}> = new Deque();

	static var folder:String = '';
	static var id:Null<Int> = null;
	static var received:Bytes = Bytes.alloc(0);

	/**
	 * Whether the thread that asks Haxe was started.
	 */
	static var isAnswering:Bool = false;

	public static function registerHandlers(folder:String):Void
	{
		LibHaxe.folder = folder;
		Sys.putEnv('HAXE_STD_PATH', unpackStd());

		Bridge.register('haxe.start', (params, _) -> start(params.id));
		Bridge.register('haxe.write', (params, body) -> write(params.id, body));
		Bridge.register('haxe.stop', (params, _) -> stop(params.id));

		// It's the same for the next folder
		if (isAnswering)
			return;
		isAnswering = true;
		Thread.create(() ->
		{
			while (true)
			{
				final request:Null<{id:Int, hxml:String}> = requests.pop(true);
				try
				{
					if (request != null)
						answer(request);
				}
				catch (e:Exception)
				{
					// The next one still needs an answer
					trace('Haxe could not answer: ${e.details()}');
				}
			}
		});
	}

	public static function run(args:Array<String>):HaxeResult
	{
		final result = compile(args.join('\n'));
		final output:Array<String> = [];
		final errors:Array<String> = [];
		for (line in result.messages.split('\n'))
		{
			if (line.fastCodeAt(0) == OUTPUT_MARK)
				output.push(line.substr(1).replace(String.fromCharCode(OUTPUT_MARK), '\n'));
			else
				errors.push(line);
		}

		return {code: result.success ? 0 : 1, output: output.join('\n'), errors: errors.join('\n')};
	}

	/**
	 * The language server talks to it like to `haxe --wait stdio`. There is only one, a reloaded page replaces the one from before.
	 */
	static function start(newId:Int):Dynamic
	{
		stop();

		mutex.acquire();
		id = newId;
		received = Bytes.alloc(0);
		mutex.release();

		return null;
	}

	/**
	 * What it's doing right now can't be stopped, only its answer isn't sent anymore.
	 *
	 * @param only Does nothing if another one is running already
	 */
	public static function stop(?only:Int):Dynamic
	{
		mutex.acquire();
		final stopped:Null<Int> = only == null || only == id ? id : null;
		if (stopped != null)
			id = null;
		mutex.release();

		if (stopped != null)
			Bridge.emit('haxe.exit', {id: stopped, code: 0});

		return null;
	}

	/**
	 * Every request is its length as 4 bytes, then the arguments. It can come in several pieces.
	 */
	static function write(to:Int, data:Null<Bytes>):Dynamic
	{
		mutex.acquire();
		if (to != id || data == null)
		{
			mutex.release();
			throw new BridgeError('Disconnected', 'Haxe isn\'t running');
		}

		final buffer:BytesBuffer = new BytesBuffer();
		buffer.add(received);
		buffer.add(data);
		received = buffer.getBytes();
		while (received.length >= 4 && received.length - 4 >= received.getInt32(0))
		{
			final length:Int = received.getInt32(0);
			requests.add({id: to, hxml: received.getString(4, length)});
			received = received.sub(4 + length, received.length - 4 - length);
		}
		mutex.release();

		return null;
	}

	static function answer(request:{id:Int, hxml:String}):Void
	{
		if (!isRunning(request.id))
			return;

		final result = compile(request.hxml);
		if (!isRunning(request.id))
			return;

		final messages:Bytes = Bytes.ofString(result.success ? result.messages : '${result.messages}$FAILED\n');
		final data:Bytes = Bytes.alloc(4 + messages.length);
		data.setInt32(0, messages.length);
		data.blit(4, messages, 0, messages.length);
		Bridge.emit('haxe.output', {id: request.id, stream: 'stderr'}, data);
	}

	static function isRunning(id:Int):Bool
	{
		mutex.acquire();
		final running:Bool = id == LibHaxe.id;
		mutex.release();

		return running;
	}

	/**
	 * Blocks until it's done, and until the ones before it are.
	 */
	static function compile(hxml:String):{success:Bool, messages:String}
	{
		final arguments:String = '--cwd $folder\n$hxml';
		var success:Bool = false;
		var messages:String = '';
		untyped __cpp__('
			std::string text({0}.utf8_str());
			std::string output;
			{
				::hx::AutoGCFreeZone freeZone;
				{1} = runHaxe(text, output);
			}
			{2} = ::String::create(output.c_str(), (int)output.size())', arguments, success, messages);

		return {success: success, messages: messages};
	}

	/**
	 * Haxe needs real files. They're the same for everything until Haxe is updated.
	 */
	static function unpackStd():String
	{
		final zip:Null<Bytes> = Resource.getBytes('std.zip');
		if (zip == null)
			throw 'Shadow Code was built without the standard library of Haxe';

		final folder:String = Path.join([Util.getCacheFolder(), 'haxe', Crc32.make(zip).hex(8).toLowerCase()]);
		// Haxe only knows its own files when the folder has this name
		final std:String = '$folder/std';
		if (FileSystem.exists(std))
			return std;

		// Renamed once it's complete, so another editor never uses half of it
		final unpacking:String = '$folder/${Std.random(0x3FFFFFFF)}';
		for (entry in new Reader(new BytesInput(zip)).read())
		{
			final path:String = Path.join([unpacking, entry.fileName]);
			FileSystem.createDirectory(Path.directory(path));
			File.saveBytes(path, Reader.unzip(entry) ?? Bytes.alloc(0));
		}

		try
		{
			FileSystem.rename(unpacking, std);
		}
		catch (e:Exception)
		{
			// Another editor was faster
			if (!FileSystem.exists(std))
				throw e;
		}

		return std;
	}
}
#end
