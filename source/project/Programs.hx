package project;

import bridge.Bridge;
import bridge.BridgeError;
import cpp.Char;
import cpp.RawPointer;
import cpp.vm.Gc;
import haxe.SysTools;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import native.Program;
import sys.thread.Lock;
import sys.thread.Mutex;
import sys.thread.Thread;

typedef ProgramStart =
{
	var id:Int;
	var program:String;
	var args:Array<String>;
	var folder:String;
	/**
	 * NAME=value
	 */
	var environment:Array<String>;
	/**
	 * Whether `program` is a line for the shell.
	 */
	var isShell:Bool;
}

/**
 * Lets extensions start programs like git, for computers.
 */
class Programs
{
	static inline final BUFFER:Int = 65536;

	static final running:Map<Int, Bool> = [];
	static final mutex:Mutex = new Mutex();

	public static function registerHandlers():Void
	{
		// Asked for once by each page, nothing uses the ones from before then
		Bridge.register('program.environment', (_, _) ->
		{
			stopAll();

			return [for (name => value in Sys.environment()) if (!StringTools.startsWith(name, 'SHADOW_CODE')) name => value];
		});
		Bridge.register('program.start', (params, _) -> {pid: start(params, (stream, data) -> Bridge.emit('program.output', {id: params.id, stream: stream}, data), (code) -> Bridge.emit('program.exit', {id: params.id, code: code}))});
		Bridge.register('program.run', (params, body) -> run(params, body));
		Bridge.register('program.write', (params, body) -> write(params.id, body));
		Bridge.register('program.stop', (params, _) ->
		{
			Program.stop(params.id);

			return null;
		});
	}

	public static function stopAll():Void
	{
		mutex.acquire();
		for (id in running.keys())
			Program.stop(id);
		mutex.release();
	}

	/**
	 * Waits for it to finish.
	 */
	static function run(params:ProgramStart, input:Null<Bytes>):{code:Int, output:String, errors:String}
	{
		final parts:Map<String, BytesBuffer> = ['stdout' => new BytesBuffer(), 'stderr' => new BytesBuffer()];
		final done:Lock = new Lock();
		var code:Int = 0;
		start(params, (stream, data) -> parts[stream].add(data), (found) ->
		{
			code = found;
			done.release();
		});
		if (input != null)
			write(params.id, input);
		write(params.id, null);
		done.wait();

		return {code: code, output: parts['stdout'].getBytes().toString(), errors: parts['stderr'].getBytes().toString()};
	}

	static function start(params:ProgramStart, onOutput:(stream:String, data:Bytes) -> Void, onExit:(code:Int) -> Void):Int
	{
		final id:Int = params.id;
		final folder:String = params.folder;
		final program:String = params.program;
		#if windows
		// The quotes around all of it are the only ones that cmd removes
		final command:Array<String> = [params.isShell ? 'cmd.exe /d /s /c "$program"' : [program].concat(params.args).map((text) -> SysTools.quoteWinArg(text, false)).join(' ')];
		#else
		final command:Array<String> = params.isShell ? ['/bin/sh', '-c', program] : [program].concat(params.args);
		#end
		final commandCopy:RawPointer<Char> = join(command);
		final environmentCopy:RawPointer<Char> = join(params.environment);
		final pid:Int = Program.start(id, commandCopy, folder, environmentCopy);
		untyped __cpp__('free({0}); free({1})', commandCopy, environmentCopy);
		if (pid == 0)
			throw new BridgeError('NotFound', 'Could not run $program');

		mutex.acquire();
		running[id] = true;
		mutex.release();
		Thread.create(() ->
		{
			final done:Lock = new Lock();
			Thread.create(() ->
			{
				read(id, 2, (data) -> onOutput('stderr', data));
				done.release();
			});
			read(id, 1, (data) -> onOutput('stdout', data));
			done.wait();

			Gc.enterGCFreeZone();
			final code:Int = Program.free(id);
			Gc.exitGCFreeZone();
			mutex.acquire();
			running.remove(id);
			mutex.release();
			onExit(code);
		});

		return pid;
	}

	/**
	 * @param data Nothing when it was the last one.
	 */
	static function write(id:Int, data:Null<Bytes>):Dynamic
	{
		final length:Int = data == null ? 0 : data.length;
		final copy:RawPointer<Char> = toPointer(data ?? Bytes.alloc(0));
		Gc.enterGCFreeZone();
		Program.write(id, copy, length);
		Gc.exitGCFreeZone();
		untyped __cpp__('free({0})', copy);

		return null;
	}

	static function read(id:Int, stream:Int, onData:(data:Bytes) -> Void):Void
	{
		final buffer:RawPointer<Char> = untyped __cpp__('(char *)malloc({0})', BUFFER);
		while (true)
		{
			Gc.enterGCFreeZone();
			final length:Int = Program.read(id, stream, buffer, BUFFER);
			Gc.exitGCFreeZone();
			if (length <= 0)
				break;

			final data:Bytes = Bytes.alloc(length);
			untyped __cpp__('memcpy({0}->getBase(), {1}, {2})', data.getData(), buffer, length);
			onData(data);
		}
		untyped __cpp__('free({0})', buffer);
	}

	static function join(texts:Array<String>):RawPointer<Char>
	{
		final all:BytesBuffer = new BytesBuffer();
		for (text in texts)
		{
			all.addString(text);
			all.addByte(0);
		}
		all.addByte(0);

		return toPointer(all.getBytes());
	}

	/**
	 * The memory of Haxe can be moved while native code waits.
	 */
	static function toPointer(data:Bytes):RawPointer<Char>
	{
		final copy:RawPointer<Char> = untyped __cpp__('(char *)malloc({0} + 1)', data.length);
		if (data.length > 0)
			untyped __cpp__('memcpy({0}, {1}->getBase(), {2})', copy, data.getData(), data.length);

		return copy;
	}
}
