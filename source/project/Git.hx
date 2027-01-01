package project;

import bridge.Bridge;
import cpp.Char;
import cpp.ConstCharStar;
import cpp.RawPointer;
import cpp.vm.Gc;
import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import sys.thread.Mutex;
import sys.thread.Thread;
import utils.Pointers;
import utils.Util;
#if !mobile
import haxe.Http;
import haxe.io.BytesOutput;
#end

using StringTools;

/**
 * Answers the Git extension with libgit2, so nobody has to install git. See native/git/GitCommands.h
 */
@:cppInclude('GitCommands.h')
class Git
{
	/**
	 * What the extension is told that git is called. Extensions can still start the real one on computers.
	 */
	static inline final PROGRAM:String = 'libgit2';

	/**
	 * GitHub needs a while to pack big repositories.
	 */
	static inline final TIMEOUT:Float = 120;

	/**
	 * The ones that still wait for all of their input.
	 */
	static final waiting:Map<Int, {command:ProgramStart, input:BytesBuffer}> = [];
	static final mutex:Mutex = new Mutex();

	/**
	 * Of the account on GitHub.
	 */
	static var token:String = '';
	static var name:String = '';

	public static function registerHandlers():Void
	{
		#if !mobile
		// Phones have their own, with the certificates of the system
		untyped __cpp__('gitUseRequest({0})', cpp.Callable.fromStaticFunction(request));
		#end
		Bridge.register('git.account', (params, _) ->
		{
			token = params.token;
			name = params.name;

			return null;
		});
	}

	public static function isGit(params:ProgramStart):Bool
	{
		return !params.isShell && (params.program == PROGRAM #if mobile || params.program == 'git' #end);
	}

	public static function start(params:ProgramStart):Void
	{
		// Nobody has to say that there's no input for the others
		final hasInput:Bool = params.args.contains('--stdin') || params.args.contains('-');
		if (!hasInput)
		{
			finish(params, Bytes.alloc(0));
			return;
		}

		mutex.acquire();
		waiting[params.id] = {command: params, input: new BytesBuffer()};
		mutex.release();
	}

	// shortcut: one that already runs can't be stopped, needs the callbacks of libgit2 when it takes too long
	public static function stop(id:Int):Void
	{
		mutex.acquire();
		waiting.remove(id);
		mutex.release();
	}

	/**
	 * @param data Nothing when it was the last one, the command can run then.
	 * @return Whether it was for one of these.
	 */
	public static function write(id:Int, data:Null<Bytes>):Bool
	{
		mutex.acquire();
		final found = waiting[id];
		if (data == null)
			waiting.remove(id);
		else if (found != null)
			found.input.add(data);
		mutex.release();
		if (found == null)
			return false;

		if (data == null)
			finish(found.command, found.input.getBytes());

		return true;
	}

	static function finish(command:ProgramStart, input:Bytes):Void
	{
		final id:Int = command.id;
		Thread.create(() ->
		{
			final result = try run(command, input) catch (e:Exception) {code: 128, output: Bytes.alloc(0), errors: Bytes.ofString('fatal: ${e.message}\n')};
			if (result.output.length > 0)
				Bridge.emit('program.output', {id: id, stream: 'stdout'}, result.output);
			if (result.errors.length > 0)
				Bridge.emit('program.output', {id: id, stream: 'stderr'}, result.errors);
			Bridge.emit('program.exit', {id: id, code: result.code});
			if (result.errors.toString().contains('Authentication failed for \'https://github.com/'))
				Bridge.emit('git.login', {});
		});
	}

	/**
	 * For commits when nothing else was set, GitHub knows who these addresses belong to.
	 */
	static function getAuthor():Array<String>
	{
		return name == '' ? [] : [for (kind in ['AUTHOR', 'COMMITTER']) for (variable in ['NAME=$name', 'EMAIL=$name@users.noreply.github.com']) 'GIT_${kind}_$variable'];
	}

	public static function run(command:ProgramStart, input:Bytes):{code:Int, output:Bytes, errors:Bytes}
	{
		final args:RawPointer<Char> = Pointers.fromTexts(command.args);
		final environment:RawPointer<Char> = Pointers.fromTexts(command.environment.concat(getAuthor()));
		final folder:RawPointer<Char> = Pointers.fromTexts([command.folder]);
		final account:RawPointer<Char> = Pointers.fromTexts([token]);
		// The settings of the real git, if there is one
		final home:RawPointer<Char> = Pointers.fromTexts([#if mobile Util.getUserDataFolder() #else Sys.getEnv(Sys.systemName() == 'Windows' ? 'USERPROFILE' : 'HOME') ?? Util.getUserDataFolder() #end]);
		final text:RawPointer<Char> = Pointers.fromBytes(input);
		final size:Int = input.length;
		untyped __cpp__('char *said = nullptr, *problems = nullptr; int saidSize = 0, problemsSize = 0');
		Gc.enterGCFreeZone();
		final code:Int = untyped __cpp__('gitRun({0}, {1}, {2}, {3}, {4}, {5}, {6}, &said, &saidSize, &problems, &problemsSize)', args, folder, environment, text, size, account, home);
		Gc.exitGCFreeZone();
		final output:Bytes = Bytes.alloc(untyped __cpp__('saidSize'));
		final errors:Bytes = Bytes.alloc(untyped __cpp__('problemsSize'));
		untyped __cpp__('if (saidSize > 0) memcpy({0}->getBase(), said, saidSize)', output.getData());
		untyped __cpp__('if (problemsSize > 0) memcpy({0}->getBase(), problems, problemsSize)', errors.getData());
		untyped __cpp__('for (char *used : {(char *){0}, (char *){1}, (char *){2}, (char *){3}, (char *){4}, (char *){5}, said, problems}) free(used)', args, folder, environment, text, account, home);

		return {code: code, output: output, errors: errors};
	}

	#if !mobile
	/**
	 * The internet for libgit2, called while a command runs.
	 *
	 * @param answer What the site said, the other side frees it.
	 * @return The status, 0 when the site wasn't reached.
	 */
	static function request(url:ConstCharStar, type:ConstCharStar, body:RawPointer<Char>, size:Int, token:ConstCharStar, answer:RawPointer<RawPointer<Char>>, answerSize:RawPointer<Int>):Int
	{
		Gc.exitGCFreeZone();
		var status:Int = 0;
		try
		{
			final http:Http = new Http(url.toString());
			final content:String = type.toString(), password:String = token.toString();
			http.cnxTimeout = TIMEOUT;
			http.setHeader('User-Agent', 'git/2.43.0 (Shadow Code)');
			if (password != '')
				http.setHeader('Authorization', 'Basic ${haxe.crypto.Base64.encode(Bytes.ofString('x-access-token:$password'))}');
			if (content != '')
			{
				final sent:Bytes = Bytes.alloc(size);
				if (size > 0)
					untyped __cpp__('memcpy({0}->getBase(), {1}, {2})', sent.getData(), body, size);
				http.setHeader('Content-Type', content);
				http.setPostBytes(sent);
			}
			http.onStatus = (found) -> status = found;
			http.onError = (_) -> {};
			final output:BytesOutput = new BytesOutput();
			http.customRequest(content != '', output);
			final got:Bytes = output.getBytes();
			final copy:RawPointer<Char> = Pointers.fromBytes(got);
			untyped __cpp__('*{0} = {1}; *{2} = {3}', answer, copy, answerSize, got.length);
		}
		catch (e:Exception)
		{
			trace('Git could not reach the site: ${e.message}');
			status = 0;
		}
		Gc.enterGCFreeZone();

		return status;
	}
	#end
}
