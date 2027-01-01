package bridge;

#if emscripten
import bridge.WebSocket.WebSocketMessage;
import haxe.io.Bytes;

/**
 * Talks to the page around us when we run in a browser, there are no sockets. See client/src/web/host.ts
 */
@:nullSafety
@:cppInclude('web/Web.h')
class Page
{
	public static function mountStorage():Void
	{
		untyped __cpp__('::hx::AutoGCFreeZone freeZone; webMountStorage()');
	}

	/**
	 * Blocks until there is a message.
	 */
	public static function read():{client:Int, message:WebSocketMessage}
	{
		var client:Int = 0;
		var isText:Bool = false;
		var length:Int = 0;
		untyped __cpp__('
			WebRequest request;
			{
				::hx::AutoGCFreeZone freeZone;
				request = webRead();
			}
			{0} = request.client;
			{1} = request.isText;
			{2} = (int)request.data.size()', client, isText, length);
		final data:Bytes = Bytes.alloc(length);
		untyped __cpp__('if ({1} > 0) memcpy({0}->getBase(), request.data.data(), {1})', data.getData(), length);

		return {client: client, message: isText ? Text(data.toString()) : Binary(data)};
	}

	/**
	 * @param client Which one asked, or 0 for all of them.
	 */
	public static function send(client:Int, message:WebSocketMessage):Void
	{
		final isText:Bool = message.match(Text(_));
		final data:Bytes = switch (message)
		{
			case Text(text): Bytes.ofString(text);
			case Binary(data): data;
		}
		final length:Int = data.length;
		untyped __cpp__('
			std::string copy({2} > 0 ? {1}->getBase() : "", {2});
			::hx::AutoGCFreeZone freeZone;
			webSend({3}, {0}, copy.data(), {2})', isText, data.getData(), length, client);
	}

	/**
	 * For what happens before the editor is there.
	 */
	public static function tell(type:String, text:String):Void
	{
		untyped __cpp__('
			std::string kind({0}.utf8_str()), copy({1}.utf8_str());
			::hx::AutoGCFreeZone freeZone;
			webTell(kind.c_str(), copy.c_str())', type, text);
	}
}
#end
