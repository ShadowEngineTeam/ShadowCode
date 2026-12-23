package bridge;

import haxe.Exception;
import haxe.crypto.Base64;
import haxe.crypto.Sha1;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import sys.net.Socket;
import sys.thread.Mutex;

enum WebSocketMessage
{
	Text(text:String);
	Binary(data:Bytes);
}

/**
 * Server side of a WebSocket connection (RFC 6455).
 * One thread reads, any thread can send.
 */
@:nullSafety
class WebSocket
{
	static inline final HANDSHAKE_GUID:String = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
	static inline final MAX_MESSAGE_SIZE:Int = 64 * 1024 * 1024;

	static inline final OP_CONTINUATION:Int = 0x0;
	static inline final OP_TEXT:Int = 0x1;
	static inline final OP_BINARY:Int = 0x2;
	static inline final OP_CLOSE:Int = 0x8;
	static inline final OP_PING:Int = 0x9;
	static inline final OP_PONG:Int = 0xA;

	final socket:Socket;
	final sendMutex:Mutex = new Mutex();
	var closed:Bool = false;

	public function new(socket:Socket, key:String)
	{
		this.socket = socket;
		socket.setTimeout(0);
		socket.setFastSend(true);

		final accept:String = Base64.encode(Sha1.make(Bytes.ofString(key + HANDSHAKE_GUID)));
		socket.output.writeString('HTTP/1.1 101 Switching Protocols\r\n' + 'Upgrade: websocket\r\n' + 'Connection: Upgrade\r\n'
			+ 'Sec-WebSocket-Accept: $accept\r\n\r\n');
		socket.output.flush();
	}

	/**
	 * Blocks until a whole message arrives, returns null once the connection is over.
	 */
	public function read():Null<WebSocketMessage>
	{
		var parts:BytesBuffer = new BytesBuffer();
		var messageOp:Int = -1;

		try
		{
			while (true)
			{
				final first:Int = socket.input.readByte();
				final second:Int = socket.input.readByte();
				final op:Int = first & 0x0F;
				final payload:Null<Bytes> = readPayload(second, parts.length);
				if (payload == null)
					return fail(1009);

				switch (op)
				{
					case OP_TEXT | OP_BINARY:
						if (messageOp != -1)
							return fail(1002);
						messageOp = op;
						parts.add(payload);
					case OP_CONTINUATION:
						if (messageOp == -1)
							return fail(1002);
						parts.add(payload);
					case OP_PING:
						send(OP_PONG, payload);
						continue;
					case OP_PONG:
						continue;
					case OP_CLOSE:
						return fail(1000);
					default:
						return fail(1002);
				}

				if (first & 0x80 != 0)
				{
					final data:Bytes = parts.getBytes();
					return messageOp == OP_TEXT ? Text(data.toString()) : Binary(data);
				}
			}
		}
		catch (e:Exception)
		{
			// The other side is gone
			close();
		}

		return null;
	}

	public function sendText(text:String):Void
	{
		send(OP_TEXT, Bytes.ofString(text));
	}

	public function sendBinary(data:Bytes):Void
	{
		send(OP_BINARY, data);
	}

	/**
	 * Ends the connection and wakes up a blocked `read`. The socket itself belongs to whoever accepted it.
	 */
	public function close():Void
	{
		if (closed)
			return;

		closed = true;

		try
		{
			socket.shutdown(true, true);
		}
		catch (e:Exception)
		{
		}
	}

	function readPayload(second:Int, received:Int):Null<Bytes>
	{
		// Browsers always mask what they send
		if (second & 0x80 == 0)
			return null;

		var length:Int = second & 0x7F;
		if (length == 126)
			length = (socket.input.readByte() << 8) | socket.input.readByte();
		else if (length == 127)
		{
			final header:Bytes = socket.input.read(8);
			for (i in 0...4)
				if (header.get(i) != 0)
					return null;
			length = (header.get(4) << 24) | (header.get(5) << 16) | (header.get(6) << 8) | header.get(7);
		}

		if (length < 0 || length > MAX_MESSAGE_SIZE - received)
			return null;

		final mask:Bytes = socket.input.read(4);
		final payload:Bytes = socket.input.read(length);
		for (i in 0...length)
			payload.set(i, payload.get(i) ^ mask.get(i & 3));

		return payload;
	}

	function send(op:Int, payload:Bytes):Void
	{
		final length:Int = payload.length;
		final header:BytesBuffer = new BytesBuffer();
		header.addByte(0x80 | op);

		if (length < 126)
			header.addByte(length);
		else if (length < 0x10000)
		{
			header.addByte(126);
			header.addByte(length >> 8);
			header.addByte(length & 0xFF);
		}
		else
		{
			header.addByte(127);
			for (i in 0...4)
				header.addByte(0);
			for (shift in [24, 16, 8, 0])
				header.addByte((length >> shift) & 0xFF);
		}

		sendMutex.acquire();
		try
		{
			if (!closed)
			{
				socket.output.write(header.getBytes());
				socket.output.write(payload);
				socket.output.flush();
			}
		}
		catch (e:Exception)
		{
			close();
		}
		sendMutex.release();
	}

	function fail(code:Int):Null<WebSocketMessage>
	{
		final reason:Bytes = Bytes.alloc(2);
		reason.set(0, code >> 8);
		reason.set(1, code & 0xFF);
		send(OP_CLOSE, reason);
		close();

		return null;
	}
}
