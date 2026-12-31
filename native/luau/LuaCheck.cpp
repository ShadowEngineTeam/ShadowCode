#include "LuaCheck.h"

#include <cstdlib>
#include <cstring>
#include <string>
#include <unordered_set>
#include <vector>

#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/Parser.h"

/**
 * What's written or called isn't visited again as read.
 */
struct GlobalFinder : Luau::AstVisitor
{
	std::unordered_set<std::string> functions;
	std::unordered_set<std::string> assigned;
	std::unordered_set<std::string> used;
	std::vector<Luau::AstExprGlobal *> written;
	std::vector<Luau::AstExprCall *> called;
	std::vector<Luau::AstExprGlobal *> read;
	std::unordered_set<Luau::AstLocal *> localFunctions;
	std::vector<Luau::AstExprCall *> withText;
	std::vector<Luau::AstExprCall *> withHaxe;

	std::vector<std::pair<Luau::AstExprIndexName *, bool>> fields;
	std::vector<std::string> keys;
	std::unordered_set<std::string> tables;
	std::unordered_set<std::string> open;

	const char *code;
	std::vector<size_t> lines{0};

	GlobalFinder(const char *code, size_t length) : code(code)
	{
		for (size_t i = 0; i < length; i++)
			if (code[i] == '\n')
				lines.push_back(i + 1);
	}

	bool visit(Luau::AstStatLocalFunction *node) override
	{
		localFunctions.insert(node->name);

		return true;
	}

	static std::string getName(Luau::AstExpr *value)
	{
		if (auto *global = value->as<Luau::AstExprGlobal>())
			return std::string("G") + global->name.value;
		if (auto *local = value->as<Luau::AstExprLocal>())
			return std::string("L") + local->local->name.value;
		return "?";
	}

	/**
	 * A variable that only ever is a table from this file has no other fields than the ones in the file.
	 */
	void setTable(const std::string &name, Luau::AstExpr *value)
	{
		if (value != nullptr && value->is<Luau::AstExprTable>())
			tables.insert(name);
		else
			open.insert(name);
	}

	void addField(Luau::AstExpr *target)
	{
		if (auto *field = target->as<Luau::AstExprIndexName>())
		{
			fields.push_back({field, true});
			field->expr->visit(this);
		}
		else
			target->visit(this);
	}

	bool visit(Luau::AstExprIndexName *node) override
	{
		fields.push_back({node, false});

		return true;
	}

	bool visit(Luau::AstExprIndexExpr *node) override
	{
		if (auto *text = node->index->as<Luau::AstExprConstantString>())
			keys.push_back(std::string(text->value.data, text->value.size));
		else
			open.insert(getName(node->expr));

		return true;
	}

	bool visit(Luau::AstExprTable *node) override
	{
		for (const Luau::AstExprTable::Item &item : node->items)
			if (auto *key = item.key == nullptr ? nullptr : item.key->as<Luau::AstExprConstantString>())
				keys.push_back(std::string(key->value.data, key->value.size));

		return true;
	}

	bool visit(Luau::AstStatLocal *node) override
	{
		for (size_t i = 0; i < node->vars.size; i++)
			setTable(std::string("L") + node->vars.data[i]->name.value, i < node->values.size ? node->values.data[i] : nullptr);
		for (size_t i = 0; i < node->vars.size && i < node->values.size; i++)
			if (canBeFunction(node->values.data[i]))
				localFunctions.insert(node->vars.data[i]);

		return true;
	}

	/**
	 * Like `local add = math.add`.
	 */
	static bool canBeFunction(Luau::AstExpr *value)
	{
		return value->is<Luau::AstExprFunction>() || value->is<Luau::AstExprIndexName>() || value->is<Luau::AstExprGlobal>() || value->is<Luau::AstExprLocal>();
	}

	/**
	 * `tag'.x'` calls tag, but it's really a missing `..` or `,`. Lua only complains when it runs.
	 */
	void checkText(Luau::AstExprCall *node)
	{
		if (node->args.size != 1 || !node->args.data[0]->is<Luau::AstExprConstantString>())
			return;

		const Luau::Position &start = node->args.data[0]->location.begin;
		const Luau::Position &end = node->location.end;
		if (code[lines[end.line] + end.column - 1] == ')' || start.line != node->func->location.end.line)
			return;

		if (auto *local = node->func->as<Luau::AstExprLocal>())
		{
			if (localFunctions.count(local->local) == 0)
				withText.push_back(node);
		}
		else if (node->func->is<Luau::AstExprGlobal>() || node->func->is<Luau::AstExprCall>() || node->func->is<Luau::AstExprGroup>())
			withText.push_back(node);
	}

	bool visit(Luau::AstStatAssign *node) override
	{
		for (size_t i = 0; i < node->vars.size && i < node->values.size; i++)
			if (auto *global = node->vars.data[i]->as<Luau::AstExprGlobal>(); global != nullptr && canBeFunction(node->values.data[i]))
				functions.insert(global->name.value);
		for (size_t index = 0; index < node->vars.size; index++)
		{
			Luau::AstExpr *target = node->vars.data[index];
			if (target->is<Luau::AstExprGlobal>() || target->is<Luau::AstExprLocal>())
				setTable(getName(target), index < node->values.size ? node->values.data[index] : nullptr);
			if (auto *global = target->as<Luau::AstExprGlobal>())
			{
				assigned.insert(global->name.value);
				written.push_back(global);
			}
			else
				addField(target);
		}
		for (Luau::AstExpr *value : node->values)
			value->visit(this);

		return false;
	}

	bool visit(Luau::AstStatFunction *node) override
	{
		auto *global = node->name->as<Luau::AstExprGlobal>();
		if (global == nullptr)
		{
			addField(node->name);
			node->func->visit(this);

			return false;
		}

		functions.insert(global->name.value);
		node->func->visit(this);

		return false;
	}

	bool visit(Luau::AstExprCall *node) override
	{
		checkText(node);
		auto *global = node->func->as<Luau::AstExprGlobal>();
		if (global == nullptr)
			return true;

		used.insert(global->name.value);
		called.push_back(node);
		if (global->name == "runHaxeCode" && node->args.size > 0 && node->args.data[0]->is<Luau::AstExprConstantString>())
			withHaxe.push_back(node);
		for (Luau::AstExpr *argument : node->args)
			argument->visit(this);

		return false;
	}

	bool visit(Luau::AstExprGlobal *node) override
	{
		used.insert(node->name.value);
		read.push_back(node);

		return true;
	}
};

static void add(std::string &result, char kind, const Luau::Location &place, std::string text)
{
	for (char &character : text)
		if (character == '\n')
			character = ' ';

	result += kind;
	for (unsigned int number : {place.begin.line, place.begin.column, place.end.line, place.end.column})
		result += ' ' + std::to_string(number);
	result += ' ' + text + '\n';
}

/**
 * String, number, bool, table, function, nil, unknown, or + for possibly more than one.
 */
static char getKind(Luau::AstExpr *value, bool isLast)
{
	if (auto *group = value->as<Luau::AstExprGroup>())
		return getKind(group->expr, false);
	if (value->is<Luau::AstExprConstantString>() || value->is<Luau::AstExprInterpString>())
		return 's';
	if (value->is<Luau::AstExprConstantNumber>())
		return 'n';
	if (value->is<Luau::AstExprConstantBool>())
		return 'b';
	if (value->is<Luau::AstExprTable>())
		return 't';
	if (value->is<Luau::AstExprFunction>())
		return 'f';
	if (value->is<Luau::AstExprConstantNil>())
		return 'z';
	if (auto *unary = value->as<Luau::AstExprUnary>())
		return unary->op == Luau::AstExprUnary::Op::Not ? 'b' : unary->op == Luau::AstExprUnary::Op::Minus ? 'n' : 'u';
	if (auto *binary = value->as<Luau::AstExprBinary>())
		return binary->op == Luau::AstExprBinary::Op::Concat ? 'c' : 'u';
	if (isLast && (value->is<Luau::AstExprCall>() || value->is<Luau::AstExprVarargs>()))
		return '+';
	return 'u';
}

static std::string toText(const Luau::AstArray<char> &text)
{
	return std::string(text.data, text.size);
}

static void addCall(std::string &result, Luau::AstExprCall *call, const std::string &name)
{
	std::string kinds;
	for (size_t i = 0; i < call->args.size; i++)
		kinds += getKind(call->args.data[i], i + 1 == call->args.size);
	add(result, 'A', call->func->location, name + ' ' + kinds);

	for (size_t i = 0; i < call->args.size; i++)
	{
		std::string start = std::to_string(i) + ' ';
		if (auto *text = call->args.data[i]->as<Luau::AstExprConstantString>())
			add(result, 'P', text->location, start + toText(text->value));
		else if (auto *table = call->args.data[i]->as<Luau::AstExprTable>())
		{
			for (const Luau::AstExprTable::Item &item : table->items)
				if (auto *key = item.key == nullptr ? nullptr : item.key->as<Luau::AstExprConstantString>())
					add(result, 'K', key->location, start + toText(key->value));
		}
	}
}

char *checkLua(const char *code, size_t length)
{
	Luau::Allocator allocator;
	Luau::AstNameTable names(allocator);
	Luau::ParseResult parsed = Luau::Parser::parse(code, length, names, allocator);

	std::string result;
	for (const Luau::ParseError &error : parsed.errors)
		add(result, 'E', error.getLocation(), error.getMessage());

	// Half of the code can be missing with an error
	if (parsed.errors.empty())
	{
		GlobalFinder finder(code, length);
		parsed.root->visit(&finder);
		for (Luau::AstExprCall *call : finder.withText)
		{
			auto *global = call->func->as<Luau::AstExprGlobal>();
			if (global == nullptr || finder.functions.count(global->name.value) == 0)
				add(result, 'T', call->args.data[0]->location, global == nullptr ? "" : global->name.value);
		}
		for (Luau::AstExprCall *call : finder.withHaxe)
		{
			std::string brought;
			auto *variables = call->args.size > 1 ? call->args.data[1]->as<Luau::AstExprTable>() : nullptr;
			if (variables != nullptr)
				for (const Luau::AstExprTable::Item &item : variables->items)
					if (item.key != nullptr && item.key->is<Luau::AstExprConstantString>())
					{
						brought += toText(item.key->as<Luau::AstExprConstantString>()->value) + ' ';
					}
			add(result, 'H', call->args.data[0]->location, brought);
		}

		for (Luau::AstExprCall *call : finder.called)
		{
			std::string name = call->func->as<Luau::AstExprGlobal>()->name.value;
			if (finder.functions.count(name) == 0 && finder.assigned.count(name) == 0)
				addCall(result, call, name);
		}

		// The names before the fields that need them
		for (const std::string &key : finder.keys)
			add(result, 'D', parsed.root->location, key);
		for (const auto &[field, isWritten] : finder.fields)
			if (isWritten)
				add(result, 'D', field->indexLocation, field->index.value);
		for (const auto &[field, isWritten] : finder.fields)
		{
			std::string owner = GlobalFinder::getName(field->expr);
			if (field->expr->is<Luau::AstExprConstantString>())
				owner = "S";
			else if (finder.tables.count(owner) > 0 && finder.open.count(owner) == 0)
				owner = "T" + owner.substr(1);
			else if (owner[0] == 'G' && finder.assigned.count(owner.substr(1)) > 0)
				owner = "?";
			if (!isWritten)
				add(result, 'I', field->indexLocation, owner + field->op + field->index.value);
		}

		auto addMissing = [&](char kind, const auto &expressions) {
			for (Luau::AstExpr *expression : expressions)
			{
				auto *call = expression->as<Luau::AstExprCall>();
				auto *global = (call == nullptr ? expression : call->func)->as<Luau::AstExprGlobal>();
				std::string name = global->name.value;
				bool isKnown = finder.functions.count(name) > 0 || (kind == 'W' ? finder.used : finder.assigned).count(name) > 0;
				if (!isKnown)
					add(result, kind, global->location, name);
			}
		};
		addMissing('C', finder.called);
		addMissing('R', finder.read);
		addMissing('W', finder.written);
	}

	char *copy = static_cast<char *>(malloc(result.size() + 1));
	if (copy != nullptr)
		memcpy(copy, result.c_str(), result.size() + 1);

	return copy;
}
