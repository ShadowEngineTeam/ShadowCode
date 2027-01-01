package scripts;

import bridge.Bridge;
import cpp.ConstCharStar;
import haxe.Exception;
import hscript.Expr;
import scripts.ScriptNames;

/**
 * Finds mistakes in scripts with the parsers that Shadow Engine has, without running them.
 */
@:nullSafety
@:buildXml('<include name="../../native/Build.xml" />')
@:cppInclude('luau/LuaCheck.h')
@:cppInclude('BigStack.h')
class ScriptChecker
{
	public static function registerHandlers():Void
	{
		Bridge.register('scripts.checkLua', (_, body) -> withBigStack(() -> checkLua(body?.toString() ?? '')));
		Bridge.register('scripts.checkHScript', (_, body) -> withBigStack(() -> checkHScript(body?.toString() ?? '')));
	}

	/**
	 * Parsers call themselves for everything inside of something else.
	 */
	static function withBigStack<T>(check:Void->T):T
	{
		var result:Null<T> = null;
		var error:Null<Exception> = new Exception('There was no thread for it');
		final job:Void->Void = () ->
		{
			try
			{
				result = check();
				error = null;
			}
			catch (e:Exception)
			{
				error = e;
			}
		};

		untyped __cpp__('
			struct Call
			{
				static void run(void *data)
				{
					hx::NativeAttach attach;
					(*static_cast< ::Dynamic *>(data))();
				}
			};
			::Dynamic call = {0};
			hx::EnterGCFreeZone();
			runWithBigStack(Call::run, &call);
			hx::ExitGCFreeZone()', job);

		if (error != null)
			throw error;

		return cast result;
	}

	/**
	 * @return A line for each, see native/luau/LuaCheck.h.
	 */
	static function checkLua(code:String):String
	{
		final text:ConstCharStar = code;
		untyped __cpp__('char *found = ::checkLua({0}, strlen({0}))', text);
		final result:Null<String> = untyped __cpp__('::String::create(found)');
		untyped __cpp__('::free(found)');

		return result ?? '';
	}

	/**
	 * It stops at the first mistake, and only has content when there is none.
	 */
	static function checkHScript(code:String):{?error:{start:Int, end:Int, message:String}, ?content:ScriptContent}
	{
		final parser:SafeParser = new SafeParser();
		parser.allowTypes = true;
		parser.allowMetadata = true;
		parser.allowRegex = true;
		parser.allowJSON = true;
		try
		{
			return {content: ScriptNames.find(parser.parseString(code))};
		}
		catch (error:Error)
		{
			return {error: {start: error.pmin, end: error.pmax + 1, message: hscript.Printer.errorMessage(error.e)}};
		}
		catch (error:Exception)
		{
			return {error: {start: code.length, end: code.length, message: error.message}};
		}
	}
}
