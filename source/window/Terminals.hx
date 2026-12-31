package window;

import bridge.Bridge;
import bridge.BridgeError;
import cpp.Char;
import cpp.RawPointer;
import cpp.vm.Gc;
import haxe.io.Bytes;
import native.Terminal;
import sys.FileSystem;
import sys.thread.Mutex;
import sys.thread.Thread;

/**
 * The terminals of the editor, for computers. What comes out of them is sent as it comes.
 */
class Terminals
{
	static inline final BUFFER:Int = 65536;

	static final running:Map<Int, Bool> = [];
	static final mutex:Mutex = new Mutex();

	public static function registerHandlers():Void
	{
		Bridge.register('terminal.shell', (_, _) -> {path: getShell()});
		Bridge.register('terminal.start', (params, _) -> start(params.id, params.program, params.folder, params.columns, params.rows));
		Bridge.register('terminal.write', (params, body) -> write(params.id, body));
		Bridge.register('terminal.resize', (params, _) ->
		{
			Terminal.resize(params.id, params.columns, params.rows);

			return null;
		});
		Bridge.register('terminal.stop', (params, _) ->
		{
			Terminal.stop(params.id);

			return null;
		});
	}

	public static function stopAll():Void
	{
		mutex.acquire();
		for (id in running.keys())
			Terminal.stop(id);
		mutex.release();
	}

	static function getShell():String
	{
		#if windows
		final shell:String = '${Sys.getEnv('SystemRoot')}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';

		return FileSystem.exists(shell) ? shell : Sys.getEnv('COMSPEC') ?? 'cmd.exe';
		#else
		return Sys.getEnv('SHELL') ?? '/bin/sh';
		#end
	}

	static function start(id:Int, program:String, folder:String, columns:Int, rows:Int):{pid:Int}
	{
		final command:String = #if windows '"$program"' #else program #end;
		final pid:Int = Terminal.start(id, command, FileSystem.exists(folder) ? folder : Sys.getCwd(), columns, rows);
		if (pid == 0)
			throw new BridgeError('Internal', 'The terminal could not be started: $program');

		mutex.acquire();
		running[id] = true;
		mutex.release();
		Thread.create(() -> read(id));

		return {pid: pid};
	}

	static function write(id:Int, data:Bytes):Dynamic
	{
		// The memory of Haxe can be moved while this waits
		final length:Int = data.length;
		final copy:RawPointer<Char> = untyped __cpp__('(char *)malloc({0} + 1)', length);
		untyped __cpp__('memcpy({0}, {1}->getBase(), {2})', copy, data.getData(), length);
		Gc.enterGCFreeZone();
		Terminal.write(id, copy, length);
		Gc.exitGCFreeZone();
		untyped __cpp__('free({0})', copy);

		return null;
	}

	static function read(id:Int):Void
	{
		final buffer:RawPointer<Char> = untyped __cpp__('(char *)malloc({0})', BUFFER);
		while (true)
		{
			Gc.enterGCFreeZone();
			final length:Int = Terminal.read(id, buffer, BUFFER);
			Gc.exitGCFreeZone();
			if (length <= 0)
				break;

			final data:Bytes = Bytes.alloc(length);
			untyped __cpp__('memcpy({0}->getBase(), {1}, {2})', data.getData(), buffer, length);
			Bridge.emit('terminal.output', {id: id}, data);
		}
		untyped __cpp__('free({0})', buffer);

		mutex.acquire();
		running.remove(id);
		mutex.release();
		Gc.enterGCFreeZone();
		final code:Int = Terminal.free(id);
		Gc.exitGCFreeZone();
		Bridge.emit('terminal.exit', {id: id, code: code});
	}
}
