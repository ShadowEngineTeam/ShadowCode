package scripts;

import hscript.Expr;
import hscript.Tools;

typedef ScriptName =
{
	name:String,
	start:Int,
	end:Int,
	/**
	 * `read`, `written` when that's all that happens to it, or `member`.
	 */
	kind:String,
	/**
	 * The class it should be in for members, or `game`.
	 */
	?owner:String
}

/**
 * Finds the names in an HScript file that it doesn't have itself.
 */
@:nullSafety
class ScriptNames
{
	/**
	 * With the ones that hide something of the engine.
	 */
	final declared:Map<String, Bool> = [];

	final imported:Map<String, Bool> = [];
	final assigned:Map<String, Bool> = [];
	final read:Map<String, Bool> = [];
	final names:Array<ScriptName> = [];

	/**
	 * Names can come from somewhere that isn't in the file.
	 */
	var isOpen:Bool = false;

	function new() {}

	public static function find(code:Expr):Array<ScriptName>
	{
		final finder:ScriptNames = new ScriptNames();
		finder.visit(code);

		return finder.isOpen ? [] : finder.names.filter(finder.isMissing);
	}

	function isMissing(entry:ScriptName):Bool
	{
		if (entry.owner != null)
			return !declared.exists(entry.owner);

		return !declared.exists(entry.name) && !imported.exists(entry.name) && !(entry.kind == 'read' ? assigned : read).exists(entry.name);
	}

	function visit(e:Null<Expr>):Void
	{
		if (e == null)
			return;

		switch (Tools.expr(e))
		{
			case EIdent(name):
				read.set(name, true);
				names.push({name: name, start: e.pmin, end: e.pmax + 1, kind: 'read'});
			case EBinop(OpAssign, target, value):
				visit(value);
				switch (Tools.expr(target))
				{
					case EIdent(name):
						assigned.set(name, true);
						names.push({name: name, start: target.pmin, end: target.pmax + 1, kind: 'written'});
					default:
						visit(target);
				}
			case EField(object, name):
				if (isPackage(e))
					return;

				visit(object);
				final owner:Null<String> = getOwner(object);
				if (owner != null)
					names.push({name: name, start: e.pmin, end: e.pmax + 1, kind: 'member', owner: owner});
			case EVar(name, _, value):
				// Hides nothing when it's the same
				if (value == null || name != 'game' || getOwner(value) != 'game')
					declared.set(name, true);
				visit(value);
			case EFunction(args, body, name):
				if (name != null)
					declared.set(name, true);
				for (arg in args)
				{
					declared.set(arg.name, true);
					visit(arg.value);
				}
				visit(body);
			case EFor(name, iterator, body, second):
				declared.set(name, true);
				if (second != null)
					declared.set(second, true);
				visit(iterator);
				visit(body);
			case ETry(body, catches):
				visit(body);
				for (block in catches)
				{
					declared.set(block.v, true);
					visit(block.expr);
				}
			case ESwitch(value, cases, otherwise):
				visit(value);
				for (block in cases)
				{
					// These are names of enums, or new variables
					for (pattern in block.values)
						declarePattern(pattern);
					visit(block.guard);
					visit(block.expr);
				}
				visit(otherwise);
			case EMeta(_, _, inner):
				visit(inner);
			case EImport(path, name, _, isStar):
				if (isStar == true)
					isOpen = true;
				imported.set(name ?? path.substr(path.lastIndexOf('.') + 1), true);
			case EClass(_) | EInterface(_) | EEnum(_) | ETypedef(_) | EAbstract(_):
				isOpen = true;
			default:
				Tools.iter(e, visit);
		}
	}

	function declarePattern(e:Expr):Void
	{
		switch (Tools.expr(e))
		{
			case EIdent(name):
				declared.set(name, true);
			case EField(_):
			default:
				Tools.iter(e, declarePattern);
		}
	}

	static function getOwner(object:Expr):Null<String>
	{
		return switch (Tools.expr(object))
		{
			case EIdent(name): name;
			case EField(Tools.expr(_) => EIdent('PlayState'), 'instance') | EField(Tools.expr(_) => EIdent('FlxG'), 'state'): 'game';
			default: null;
		}
	}

	/**
	 * Like `flixel.FlxG`.
	 */
	static function isPackage(e:Expr):Bool
	{
		return switch (Tools.expr(e))
		{
			case EField(object, name): isLower(object) && ~/^[A-Z]/.match(name) || isPackage(object);
			default: false;
		}
	}

	static function isLower(e:Expr):Bool
	{
		return switch (Tools.expr(e))
		{
			case EIdent(name): name != 'game' && name != 'this' && ~/^[a-z]/.match(name);
			case EField(object, name): isLower(object) && ~/^[a-z]/.match(name);
			default: false;
		}
	}
}
