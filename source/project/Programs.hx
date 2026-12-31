package project;

import bridge.Bridge;
import bridge.BridgeError;
import cpp.Char;
import cpp.RawPointer;
import cpp.vm.Gc;
import haxe.SysTools;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
#if !mobile
import native.Program;
#end
import sys.thread.Lock;
import sys.thread.Mutex;
import sys.thread.Thread;
import utils.Pointers;

/**
 * Lets extensions start programs. Phones only have our own git.
 */
class Programs
{
	static inline final BUFFER:Int = 65536;

	static final running:Map<Int, Bool> = [];
	static final mutex:Mutex = new Mutex();

	public static function registerHandlers():Void
	{
		Git.registerHandlers();
		// Asked for once by each page, nothing uses the ones from before then
		Bridge.register('program.environment', (_, _) ->
		{
			stopAll();

			return [for (name => value in Sys.environment()) if (!StringTools.startsWith(name, 'SHADOW_CODE')) name => value];
		});
		Bridge.register('program.start', (params, _) ->
		{
			if (Git.isGit(params))
			{
				Git.start(params);

				return {pid: 1};
			}

			return {pid: start(params, (stream, data) -> Bridge.emit('program.output', {id: params.id, stream: stream}, data), (code) -> Bridge.emit('program.exit', {id: params.id, code: code}))};
		});
		Bridge.register('program.run', (params, body) ->
		{
			if (!Git.isGit(params))
				return run(params, body);

			final result = Git.run(params, body ?? Bytes.alloc(0));

			return {code: result.code, output: result.output.toString(), errors: result.errors.toString()};
		});
		Bridge.register('program.write', (params, body) ->
		{
			if (!Git.write(params.id, body))
				write(params.id, body);

			return null;
		});
		Bridge.register('program.stop', (params, _) ->
		{
			Git.stop(params.id);
			#if !mobile
			Program.stop(params.id);
			#end

			return null;
		});
	}

	#if mobile
	static function start(params:ProgramStart, _:Dynamic, _:Dynamic):Int
	{
		throw new BridgeError('NotFound', 'Phones can not run ${params.program}');
	}

	static function run(params:ProgramStart, _:Dynamic):Dynamic
	{
		throw new BridgeError('NotFound', 'Phones can not run ${params.program}');
	}

	static function write(_:Int, _:Dynamic):Void {}

	static function stopAll():Void {}
	#else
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
		final commandCopy:RawPointer<Char> = Pointers.fromTexts(command);
		final environmentCopy:RawPointer<Char> = Pointers.fromTexts(params.environment);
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
	static function write(id:Int, data:Null<Bytes>):Void
	{
		final length:Int = data == null ? 0 : data.length;
		final copy:RawPointer<Char> = Pointers.fromBytes(data ?? Bytes.alloc(0));
		Gc.enterGCFreeZone();
		Program.write(id, copy, length);
		Gc.exitGCFreeZone();
		untyped __cpp__('free({0})', copy);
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
	#end
}
