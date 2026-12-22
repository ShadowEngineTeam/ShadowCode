package monaco;

import haxe.atomic.AtomicBool;
import haxe.io.Bytes;
import haxe.io.Path;
import haxe.io.Mime;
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
	public static final DEFAULT_IP:String = '127.0.0.1';
	public static final DEFAULT_PORT:Int = 8080;
	private static final TIMEOUT_DURATION:Float = 10;

	public static var serverPort(default, null):Int = DEFAULT_PORT;
	public static var server:Null<Socket>;
	public static var running(default, null):AtomicBool = new AtomicBool(false);

	public static function startServer(root:String, ?port:Int):Void
	{
		server = new Socket();
		// server.setBlocking(false);
		final bindPort:Int = port == null ? 0 : port;
		server.bind(new Host(DEFAULT_IP), bindPort);
		server.listen(64);
		serverPort = server.host().port;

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

			while (true)
			{
				var line:String = client.input.readLine();
				if (line == null || line.length <= 0)
					break;
			}

			var path:String = requestLine.split(" ")[1];
			if (!path.startsWith('/'))
				path = '/' + path;

			var queryIndex = path.indexOf('?');
			if (queryIndex != -1)
				path = path.substr(0, queryIndex);
			var absolutePath:String = root + path;

			if (!exists(absolutePath))
			{
				sendError(client);
				return;
			}

			var data:Null<Bytes> = getData(absolutePath);
			var contentType:String = getMime(absolutePath);

			if (data == null)
			{
				sendError(client);
				return;
			}

			var header = formatData(data, contentType);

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
			if (server != null)
			{
				server.close();
				server = null;
				serverPort = DEFAULT_PORT;
			}
		}
	}

	private static inline function exists(file:String):Bool
	{
		return FileSystem.exists(file) || Resource.listNames().contains(file);
	}

	private static inline function getData(file:String):Null<Bytes>
	{
		if (FileSystem.exists(file))
		{
			trace('Serving file from file system: $file');
			return File.getBytes(file);
		}
		trace('Serving file from resources: ${file}');
		return Resource.getBytes(file);
	}

	private static inline function formatData(data:Bytes, mime:String):String
	{
		return "HTTP/1.1 200 OK\r\n"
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
		var response = "HTTP/1.1 404 Not Found\r\n\r\n404";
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
			case "ttf": "font/ttf";
			case "woff": "font/woff";
			case "woff2": "font/woff2";
			default: Mime.ApplicationOctetStream;
		}
	}
}
