package scripts;

import hscript.Expr;
import hscript.Parser;

/**
 * The parser calls itself for everything inside of something else, too much of that would crash the app.
 */
class SafeParser extends Parser
{
	static inline final MAX_DEPTH:Int = 1000;

	var depth:Int = 0;

	override function parseExpr():Expr
	{
		enter();
		final result:Expr = super.parseExpr();
		depth--;

		return result;
	}

	override function parseExprNext(e:Expr):Expr
	{
		enter();
		final result:Expr = super.parseExprNext(e);
		depth--;

		return result;
	}

	override function parseType():CType
	{
		enter();
		final result:CType = super.parseType();
		depth--;

		return result;
	}

	override function parseTypeNext(type:CType):CType
	{
		enter();
		final result:CType = super.parseTypeNext(type);
		depth--;

		return result;
	}

	// It does this for every #if
	override function token():Token
	{
		enter();
		final result:Token = super.token();
		depth--;

		return result;
	}

	/**
	 * Mistakes end all of it, so nothing has to count back then.
	 */
	function enter():Void
	{
		if (++depth > MAX_DEPTH)
			error(ECustom('There is too much inside of each other here'), tokenMin, tokenMax);
	}
}
