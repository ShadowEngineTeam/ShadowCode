package utils;

import bridge.Bridge;
import bridge.BridgeError;
import haxe.Http;

/**
 * GitHub doesn't let websites use its login, so the page asks us. Phones do this in their app.
 */
@:nullSafety
class GitHubLogin
{
	static inline final TIMEOUT:Float = 15;

	public static function registerHandlers():Void
	{
		Bridge.register('github.login', (params, _) -> request(params.path, params.body));
	}

	/**
	 * @return What GitHub answered, as text with JSON.
	 */
	static function request(path:String, body:String):{text:String}
	{
		final http:Http = new Http('https://github.com/login/$path');
		http.cnxTimeout = TIMEOUT;
		http.setHeader('Accept', 'application/json');
		http.setHeader('Content-Type', 'application/json');
		http.setPostData(body);

		var text:Null<String> = null;
		var problem:String = '';
		http.onData = (data) -> text = data;
		http.onError = (message) -> problem = message;
		http.request(true);
		if (text == null)
			throw new BridgeError('Internal', 'GitHub could not be reached: $problem');

		return {text: text};
	}
}
