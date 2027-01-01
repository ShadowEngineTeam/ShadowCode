package scripts;

import hscript.Expr;
import hscript.Tools;

typedef ScriptName =
{
	name:String,
	start:Int,
	end:Int,
	/**
	 * `read`, or `written` when that's all that happens to it.
	 */
	kind:String
}

/**
 * Something like `game.boyfriend.playAnim('hey')`, from the first name on.
 */
typedef ScriptChain = Array<ScriptStep>;

typedef ScriptStep =
{
	/**
	 * `[]` for what's in an array.
	 */
	name:String,
	end:Int,
	/**
	 * How many arguments it's called with, missing when it isn't.
	 */
	?args:Int
}

/**
 * What's known about a variable, nothing means that it can be anything.
 */
typedef ScriptVariable =
{
	name:String,
	?type:String,
	?chain:ScriptChain
}

typedef ScriptContent =
{
	names:Array<ScriptName>,
	chains:Array<ScriptChain>,
	variables:Array<ScriptVariable>,
	/**
	 * The names of classes and where they are from.
	 */
	imports:Array<Array<String>>,
	/**
	 * What's created with `new`.
	 */
	created:Array<{name:String, start:Int, args:Int}>,
	/**
	 * Like the scripts of V-Slice, names without anything before them are their own.
	 */
	isClass:Bool
}

/**
 * Finds the names in an HScript file that it doesn't have itself, and how it uses the ones of the engine.
 */
@:nullSafety
class ScriptNames
{
	final declared:Map<String, Bool> = [];

	final imported:Map<String, Bool> = [];
	final assigned:Map<String, Bool> = [];
	final read:Map<String, Bool> = [];
	final names:Array<ScriptName> = [];
	final chains:Array<ScriptChain> = [];
	final variables:Array<ScriptVariable> = [];
	final imports:Array<Array<String>> = [];
	final created:Array<{name:String, start:Int, args:Int}> = [];

	/**
	 * Names can come from somewhere that isn't in the file.
	 */
	var isOpen:Bool = false;

	var isClass:Bool = false;

	function new() {}

	public static function find(code:Expr):ScriptContent
	{
		final finder:ScriptNames = new ScriptNames();
		finder.visit(code);

		return {
			names: finder.isOpen ? [] : finder.names.filter(finder.isMissing),
			chains: finder.chains,
			variables: finder.variables,
			imports: finder.imports,
			created: finder.isOpen ? [] : finder.created,
			isClass: finder.isClass
		};
	}

	function isMissing(entry:ScriptName):Bool
	{
		return !declared.exists(entry.name) && !imported.exists(entry.name) && !(entry.kind == 'read' ? assigned : read).exists(entry.name);
	}

	function declare(name:String, ?type:CType, ?value:Expr):Void
	{
		declared.set(name, true);
		final known:Null<String> = type == null ? null : toName(type);
		variables.push(known != null ? {name: name, type: known} : switch (value == null ? null : Tools.expr(value))
		{
			case ENew(cl, _): {name: name, type: cl};
			case null: {name: name};
			default: {name: name, chain: value == null ? null : toChain(value)};
		});
	}

	static function toName(type:CType):Null<String>
	{
		return switch (type)
		{
			case CTPath(path, params):
				final inside:Array<String> = params == null ? [] : [for (param in params) toName(param) ?? 'Dynamic'];
				path.join('.') + (inside.length == 0 ? '' : '<${inside.join(', ')}>');
			case CTParent(inner): toName(inner);
			default: null;
		}
	}

	/**
	 * @return Null when it doesn't start with a name.
	 */
	static function toChain(e:Expr):Null<ScriptChain>
	{
		return switch (Tools.expr(e))
		{
			case EIdent(name): [{name: name, end: e.pmax + 1}];
			case EParent(inner): toChain(inner);
			case EField(object, name): toChain(object)?.concat([{name: name, end: e.pmax + 1}]);
			case EArray(object, _): toChain(object)?.concat([{name: '[]', end: e.pmax + 1}]);
			case ECall(called, args):
				final chain:Null<ScriptChain> = toChain(called);
				if (chain == null || chain[chain.length - 1].args != null)
					return null;

				chain[chain.length - 1].args = args.length;
				chain;
			default: null;
		}
	}

	/**
	 * What's inside of a chain isn't one of its own.
	 */
	function visitChain(e:Expr):Void
	{
		final chain:Null<ScriptChain> = toChain(e);
		if (chain != null && chain.length > 1)
			chains.push(chain);

		visitInside(e, chain != null);
	}

	function visitInside(e:Expr, isKnown:Bool):Void
	{
		switch (Tools.expr(e))
		{
			case EField(_) if (isPackage(e)):
			case EField(object, _) | EParent(object) if (isKnown):
				visitInside(object, true);
			case EArray(object, index) if (isKnown):
				visitInside(object, true);
				visit(index);
			case ECall(called, args) if (isKnown):
				visitInside(called, true);
				for (arg in args)
					visit(arg);
			case EField(object, _): visit(object);
			case EArray(object, index):
				visit(object);
				visit(index);
			case ECall(called, args):
				visit(called);
				for (arg in args)
					visit(arg);
			default: visit(e);
		}
	}

	function visit(e:Null<Expr>):Void
	{
		if (e == null)
			return;

		switch (Tools.expr(e))
		{
			case EIdent('_'): // What `bind` leaves open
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
			case EField(_) if (isPackage(e)):
			case EField(_) | EArray(_) | ECall(_):
				visitChain(e);
			case ENew(name, args):
				created.push({name: name, start: e.pmin, args: args.length});
				for (arg in args)
					visit(arg);
			case EVar(name, type, value):
				declare(name, type, value);
				visit(value);
			case EFunction(args, body, name):
				if (name != null)
					declare(name);
				for (arg in args)
				{
					declare(arg.name, arg.t);
					visit(arg.value);
				}
				visit(body);
			case EFor(name, iterator, body, second):
				declare(name);
				if (second != null)
					declare(second);
				visit(iterator);
				visit(body);
			case ETry(body, catches):
				visit(body);
				for (block in catches)
				{
					declare(block.v, block.t);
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
				final short:String = name ?? path.substr(path.lastIndexOf('.') + 1);
				imported.set(short, true);
				imports.push([short, path]);
			case EClass(_):
				// They also have what they extend
				isOpen = true;
				isClass = true;
				Tools.iter(e, visit);
			case EInterface(_) | EEnum(_) | ETypedef(_) | EAbstract(_):
				isOpen = true;
			default:
				Tools.iter(e, visit);
		}
	}

	function declarePattern(e:Expr):Void
	{
		switch (Tools.expr(e))
		{
			case EIdent(name) | EVar(name):
				declare(name);
			case EField(_):
			default:
				Tools.iter(e, declarePattern);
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
