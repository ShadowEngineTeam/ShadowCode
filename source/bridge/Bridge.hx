package bridge;

import bridge.WebSocket.WebSocketMessage;
import haxe.Exception;
import haxe.Json;
import haxe.extern.EitherType;
import haxe.io.Bytes;
import sys.net.Socket;
import sys.thread.FixedThreadPool;
import sys.thread.Mutex;

using StringTools;

/**
 * Answers a request from the editor. What it returns is sent back, either as JSON or `Bytes`.
 */
typedef BridgeHandler = (params:Dynamic, body:Null<Bytes>) -> Null<EitherType<{}, Bytes>>;

/**
 * Talks to the client over a WebSocket. The message types are in client/src/bridge/protocol.ts.
 *
 * Text messages are JSON. Binary ones are a 4 byte little endian length, JSON of that length, then raw data.
 */
@:nullSafety
@:cppInclude('random')
class Bridge
{
	public static inline final PATH:String = '/bridge';

	/**
	 * For single requests over HTTP. Workers can wait for those, but not for a WebSocket.
	 */
	public static inline final REQUEST_PATH:String = '/bridge/request';

	public static inline final PROTOCOL_VERSION:Int = 16;

	static inline final WORKERS:Int = 4;

	/**
	 * Pages have to send it to connect, so other websites open on this computer can't reach the files.
	 * Comes from the system, `Math.random()` is only seeded with the time and could be guessed.
	 */
	public static final token:String = createToken();

	static final handlers:Map<String, BridgeHandler> = [];
	static final connections:Array<WebSocket> = [];
	static final connectionsMutex:Mutex = new Mutex();
	static final workers:FixedThreadPool = new FixedThreadPool(WORKERS);

	/**
	 * Has to be called before the server starts. Handlers run on worker threads, possibly several at once.
	 */
	public static function register(method:String, handler:BridgeHandler):Void
	{
		handlers.set(method, handler);
	}

	/**
	 * Handles one connection, blocks until it ends.
	 */
	public static function serve(socket:Socket, key:String):Void
	{
		final connection:WebSocket = new WebSocket(socket, key);

		connectionsMutex.acquire();
		connections.push(connection);
		connectionsMutex.release();

		while (true)
		{
			final message:Null<WebSocketMessage> = connection.read();
			if (message == null)
				break;

			workers.run(() -> send(connection, answer(message)));
		}

		connectionsMutex.acquire();
		connections.remove(connection);
		connectionsMutex.release();
	}

	#if emscripten
	/**
	 * Handles everything the page asks for, never ends.
	 */
	public static function servePage():Void
	{
		while (true)
		{
			final request = Page.read();
			workers.run(() -> Page.send(request.client, answer(request.message)));
		}
	}
	#end

	/**
	 * Sends an event to every connected client.
	 */
	public static function emit(event:String, params:Dynamic, ?body:Bytes):Void
	{
		final header:Dynamic = {event: event, params: params};
		final message:WebSocketMessage = body == null ? Text(toJson(header)) : Binary(pack(header, body));
		#if emscripten
		Page.send(0, message);
		#else
		for (connection in currentConnections())
			send(connection, message);
		#end
	}

	public static function hasConnections():Bool
	{
		return currentConnections().length > 0;
	}

	public static function closeAll():Void
	{
		for (connection in currentConnections())
			connection.close();
	}

	static function currentConnections():Array<WebSocket>
	{
		connectionsMutex.acquire();
		final current:Array<WebSocket> = connections.copy();
		connectionsMutex.release();

		return current;
	}

	public static function answer(message:WebSocketMessage):WebSocketMessage
	{
		var id:Null<Int> = null;

		try
		{
			var body:Null<Bytes> = null;
			final request:Dynamic = switch (message)
			{
				case Text(text):
					Json.parse(text);
				case Binary(data):
					final headerLength:Int = data.getInt32(0);
					body = data.sub(4 + headerLength, data.length - 4 - headerLength);
					Json.parse(data.getString(4, headerLength));
			}

			id = request.id;
			final method:String = request.method;
			final handler:Null<BridgeHandler> = handlers.get(method);

			if (handler == null)
				throw new BridgeError('UnknownMethod', 'Unknown method "$method"');

			final result:Null<EitherType<{}, Bytes>> = #if mobile method.startsWith('fs.') && Documents.isDocument(request.params) ? Documents.ask(method, request.params, body) : #end handler(request.params, body);
			if (result != null && result is Bytes)
				return Binary(pack({id: id}, result));

			return Text(toJson({id: id, result: result}));
		}
		catch (e:BridgeError)
		{
			return createError(id, e.code, e.message);
		}
		catch (e:Exception)
		{
			trace('Bridge request failed: ${e.details()}');
			return createError(id, 'Internal', e.message);
		}
	}

	static function send(connection:WebSocket, message:WebSocketMessage):Void
	{
		switch (message)
		{
			case Text(text):
				connection.sendText(text);
			case Binary(data):
				connection.sendBinary(data);
		}
	}

	static function createError(id:Null<Int>, code:String, message:String):WebSocketMessage
	{
		return Text(toJson({id: id, error: {code: code, message: message}}));
	}

	/**
	 * Haxe leaves out some characters that JSON can't have like that, and the page would drop the whole message.
	 */
	static function toJson(value:Dynamic):String
	{
		return ~/[\x00-\x1f]/g.map(Json.stringify(value), (found) -> '\\u' + StringTools.hex(found.matched(0).charCodeAt(0) ?? 0, 4));
	}

	static function pack(header:Dynamic, body:Bytes):Bytes
	{
		final json:Bytes = Bytes.ofString(toJson(header));
		final packed:Bytes = Bytes.alloc(4 + json.length + body.length);
		packed.setInt32(0, json.length);
		packed.blit(4, json, 0, json.length);
		packed.blit(4 + json.length, body, 0, body.length);

		return packed;
	}

	static function createToken():String
	{
		var result:String = '';
		for (i in 0...8)
			result += StringTools.hex(untyped __cpp__('(int)std::random_device{}()'), 8);

		return result;
	}
}
