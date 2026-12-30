package languageServer;

import bridge.Bridge;
import bridge.BridgeError;
import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.Input;
import sys.io.Process;
import sys.thread.Lock;
import sys.thread.Mutex;
import sys.thread.Thread;

typedef HaxeResult =
{
	var code:Null<Int>;
	var output:String;
	var errors:String;
}

/**
 * Runner & handler for the haxe language server
 */
@:nullSafety
class HaxeRunner
{
	static final CHUNK_SIZE:Int = 65536;
	static final PROGRAMS:Array<String> = ['haxe', 'haxelib'];

	static final mutex:Mutex = new Mutex();
	static var process:Null<Process> = null;
	static var id:Int = 0;
	static var folder:String = '';

	/**
	 * @param folder Where Haxe runs, paths in the mod's hxml start from there
	 */
	public static function registerHandlers(folder:String):Void
	{
		HaxeRunner.folder = folder;

		// Macros can check it to do less work for completion
		Sys.putEnv('HAXE_COMPLETION_SERVER', '1');

		Bridge.register('haxe.run', (params, _) -> run(params.program, params.args));
		#if LIBHAXE
		LibHaxe.registerHandlers(folder);
		#else
		Bridge.register('haxe.start', (params, _) -> start(params.id, params.args));
		Bridge.register('haxe.write', (params, body) -> write(params.id, body));
		Bridge.register('haxe.stop', (params, _) -> stop(params.id));
		#end
	}

	/**
	 * Waits for it to finish.
	 */
	public static function run(program:String, args:Array<String>):HaxeResult
	{
		#if LIBHAXE
		if (program == 'haxe')
			return LibHaxe.run(args);
		#end

		final process:Process = open(program, args);
		var errors:String = '';
		final done:Lock = new Lock();
		// Both at once, Haxe would wait forever if one of them got full
		Thread.create(() ->
		{
			errors = process.stderr.readAll().toString();
			done.release();
		});
		final output:String = process.stdout.readAll().toString();
		done.wait();
		final code:Null<Int> = process.exitCode();
		process.close();

		return {code: code, output: output, errors: errors};
	}

	/**
	 * Keeps running until it's stopped. There is only one, a reloaded page replaces the one from before.
	 */
	static function start(newId:Int, args:Array<String>):Dynamic
	{
		stop();

		final started:Process = open('haxe', args);
		mutex.acquire();
		process = started;
		id = newId;
		mutex.release();

		Thread.create(() ->
		{
			forward(started.stdout, newId, 'stdout');
			Bridge.emit('haxe.exit', {id: newId, code: started.exitCode()});
		});
		Thread.create(() -> forward(started.stderr, newId, 'stderr'));

		return null;
	}

	/**
	 * @param only Does nothing if another one is running already
	 */
	public static function stop(?only:Int):Dynamic
	{
		#if LIBHAXE
		LibHaxe.stop(only);
		#end

		mutex.acquire();
		final running:Null<Process> = only == null || only == id ? process : null;
		if (running != null)
			process = null;
		mutex.release();

		if (running != null)
			running.kill();

		return null;
	}

	static function write(to:Int, data:Null<Bytes>):Dynamic
	{
		mutex.acquire();
		try
		{
			if (process == null || to != id || data == null)
				throw new BridgeError('Disconnected', 'Haxe isn\'t running');

			process.stdin.write(data);
			process.stdin.flush();
		}
		catch (e:Exception)
		{
			mutex.release();
			throw e;
		}
		mutex.release();

		return null;
	}

	static function open(program:String, args:Array<String>):Process
	{
		if (!PROGRAMS.contains(program))
			throw new BridgeError('NoPermissions', 'Not allowed to run $program');

		try
		{
			return new Process(program, ['--cwd', folder].concat(args));
		}
		catch (e:Exception)
		{
			throw new BridgeError('NotFound', 'Could not run $program');
		}
	}

	static function forward(input:Input, id:Int, stream:String):Void
	{
		final chunk:Bytes = Bytes.alloc(CHUNK_SIZE);
		try
		{
			while (true)
			{
				final length:Int = input.readBytes(chunk, 0, CHUNK_SIZE);
				Bridge.emit('haxe.output', {id: id, stream: stream}, chunk.sub(0, length));
			}
		}
		catch (e:Exception) {}
	}
}
