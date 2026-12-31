package bridge;

import haxe.io.Bytes;
import haxe.extern.EitherType;
import sys.thread.Lock;
import sys.thread.Mutex;

using StringTools;

/**
 * Files that other apps on Android keep for themselves. Only the page can ask for those, but extensions run in workers and ask us.
 */
@:nullSafety
class Documents
{
	static inline final START:String = '/saf/';
	static inline final TIMEOUT:Float = 20;

	static final waiting:Map<Int, {lock:Lock, answer:Null<{error:Null<{code:String, message:String}>, result:Null<EitherType<{}, Bytes>>}>}> = [];
	static final mutex:Mutex = new Mutex();
	static var nextId:Int = 0;

	public static function registerHandlers():Void
	{
		Bridge.register('documents.answer', (params, body) ->
		{
			mutex.acquire();
			final request = waiting[params.id];
			mutex.release();
			if (request != null)
			{
				request.answer = {error: params.error, result: params.isFile ? body ?? Bytes.alloc(0) : params.result};
				request.lock.release();
			}

			return null;
		});
	}

	public static function isDocument(params:Dynamic):Bool
	{
		return params != null && params.path is String && (params.path : String).startsWith(START);
	}

	public static function ask(method:String, params:Dynamic, body:Null<Bytes>):Null<EitherType<{}, Bytes>>
	{
		final request = {lock: new Lock(), answer: null};
		mutex.acquire();
		final id:Int = nextId++;
		waiting[id] = request;
		mutex.release();

		Bridge.emit('documents.asked', {id: id, method: method, params: params}, body);
		request.lock.wait(TIMEOUT);

		mutex.acquire();
		waiting.remove(id);
		mutex.release();

		final answer = request.answer;
		if (answer == null)
			throw new BridgeError('Disconnected', 'The app with the file does not answer');
		final error = answer.error;
		if (error != null)
			throw new BridgeError(cast error.code, error.message);

		return answer.result;
	}
}
