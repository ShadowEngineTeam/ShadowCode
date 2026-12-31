package monaco;

import bridge.Bridge;
import haxe.atomic.AtomicBool;
import haxe.io.Bytes;
import haxe.io.Path;
import haxe.io.Mime;
import project.ExtensionFiles;
import haxe.Resource;
import haxe.Exception;
import sys.io.File;
import sys.FileSystem;
import sys.net.Host;
import sys.net.Socket;
import sys.thread.Thread;

using StringTools;

@:nullSafety
class MonacoServer
{
	public static  final DEV_SERVER:String = 'http://localhost:5173';
	public static final DEFAULT_IP:String = '127.0.0.1';

	public static final DEFAULT_PORT:Int = 8080;
	private static final TIMEOUT_DURATION:Float = 10;

	public static var serverPort(default, null):Int = DEFAULT_PORT;
	public static var server:Null<Socket>;
	public static var running(default, null):AtomicBool = new AtomicBool(false);

	static function listen(port:Int):Void
	{
		final socket:Socket = new Socket();
		server = socket;
		socket.bind(new Host(DEFAULT_IP), port);
		socket.listen(64);
		serverPort = socket.host().port;
	}

	public static function startServer(root:String, ?port:Int):Void
	{
		listen(port ?? 0);

		running.store(true);
		Thread.create(() ->
		{
			while (running.load())
			{
				if (server == null)
					break;

				try
				{
					final client:Socket = server.accept();
					Thread.create(() -> update(client, root));
				}
				catch (e:Exception)
				{
					if (!running.load())
						break;

					trace('Failed to accept a client: ${e.details()}');
					Sys.sleep(0.05);
					#if ios
					// iOS closes it while the app is in the background, the page connects again by itself
					server.close();
					try
					{
						listen(serverPort);
					}
					catch (e:Exception)
					{
						trace('Could not start the server again: ${e.message}');
					}
					#end
				}
			}
		});

		trace('Monaco server running at http://$DEFAULT_IP:$serverPort');
	}

	public static function resolveAsset(path:String):String
	{
		return 'http://$DEFAULT_IP:$serverPort/$path';
	}

	public static function update(client:Socket, root:String):Void
	{
		try
		{
			client.setTimeout(TIMEOUT_DURATION);

			var requestLine:String = '';
			try
			{
				requestLine = client.input.readLine();
			}
			catch (e:Exception)
			{
				client.close();
				return;
			}

			var headers:Map<String, String> = [];
			while (true)
			{
				var line:String = client.input.readLine();
				if (line == null || line.length <= 0)
					break;

				var separator:Int = line.indexOf(':');
				if (separator != -1)
					headers.set(line.substr(0, separator).toLowerCase(), line.substr(separator + 1).trim());
			}

			var path:String = requestLine.split(" ")[1];
			if (!path.startsWith('/'))
				path = '/' + path;

			var query:String = '';
			var queryIndex = path.indexOf('?');
			if (queryIndex != -1)
			{
				query = path.substr(queryIndex + 1);
				path = path.substr(0, queryIndex);
			}

			if (path == Bridge.PATH)
			{
				var key:Null<String> = headers.get('sec-websocket-key');
				if (key == null || query != 'token=${Bridge.token}')
					client.output.writeString('HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
				else
					Bridge.serve(client, key);
				client.close();
				return;
			}

			if (path == Bridge.REQUEST_PATH)
			{
				if (query == 'token=${Bridge.token}')
					answerRequest(client, Std.parseInt(headers.get('content-length') ?? '') ?? 0, headers.get('content-type') == Mime.ApplicationOctetStream);
				else
					client.output.writeString('HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
				client.close();
				return;
			}

			path = path.urlDecode();
			if (path.split('/').contains('..') || path.contains('\\'))
			{
				sendError(client);
				client.close();
				return;
			}

			var absolutePath:String = path.startsWith(ExtensionFiles.PATH) ? ExtensionFiles.folder + path.substr(ExtensionFiles.PATH.length - 1) : root + path;

			if (!exists(absolutePath))
			{
				sendError(client);
				client.close();
				return;
			}

			var data:Null<Bytes> = getData(absolutePath);
			var contentType:String = getMime(absolutePath);

			if (data == null)
			{
				sendError(client);
				client.close();
				return;
			}

			// The names of these change with what's in them. Without this the script of the editor is prepared again on every start.
			var header = formatData(data, contentType, null, path.startsWith('/assets/'));

			client.output.writeString(header);
			client.output.write(data);

			client.output.flush();
		}
		catch (e:Exception)
		{
			if (running.load())
				trace('Update Error: ${e.details()}');
		}

		client.close();
	}

	public static function closeServer():Void
	{
		if (running.load())
		{
			running.store(false);
			Bridge.closeAll();
			if (server != null)
			{
				server.close();
				server = null;
				serverPort = DEFAULT_PORT;
			}
		}
	}

	private static function answerRequest(client:Socket, length:Int, isBinary:Bool):Void
	{
		final request:Bytes = client.input.read(length);
		switch (Bridge.answer(isBinary ? Binary(request) : Text(request.toString())))
		{
			case Text(text):
				final data:Bytes = Bytes.ofString(text);
				client.output.writeString(formatData(data, Mime.ApplicationJson, DEV_SERVER));
				client.output.write(data);
			case Binary(data):
				client.output.writeString(formatData(data, Mime.ApplicationOctetStream, DEV_SERVER));
				client.output.write(data);
		}
		client.output.flush();
	}

	private static inline function exists(file:String):Bool
	{
		return FileSystem.exists(file) || Resource.listNames().contains(file);
	}

	public static function getData(file:String):Null<Bytes>
	{
		if (FileSystem.exists(file))
		{
			trace('Serving file from file system: $file');
			return File.getBytes(file);
		}
		trace('Serving file from resources: ${file}');
		return Resource.getBytes(file);
	}

	private static inline function formatData(data:Bytes, mime:String, ?allowedPage:String, isKept:Bool = false):String
	{
		return "HTTP/1.1 200 OK\r\n"
			+ (allowedPage == null ? '' : 'Access-Control-Allow-Origin: $allowedPage\r\n')
			+ (isKept ? 'Cache-Control: public, max-age=31536000, immutable\r\n' : '')
			+ "Content-Type: "
			+ mime
			+ "\r\n"
			+ "Content-Length: "
			+ data.length
			+ "\r\n"
			+ "Connection: close\r\n\r\n";
	}

	private static function sendError(client:Socket):Void
	{
		var response = "HTTP/1.1 404 Not Found\r\nContent-Length: 3\r\nConnection: close\r\n\r\n404";
		client.output.writeString(response);
	}

	private static function getMime(path:String):String
	{
		return switch (Path.extension(path))
		{
			case "html": Mime.TextHtml;
			case "js": Mime.ApplicationJavascript;
			case "css": Mime.TextCss;
			case "json": Mime.ApplicationJson;
			case "wasm": "application/wasm";
			case "svg": "image/svg+xml";
			case "ttf": "font/ttf";
			case "woff": "font/woff";
			case "woff2": "font/woff2";
			default: Mime.ApplicationOctetStream;
		}
	}
}
