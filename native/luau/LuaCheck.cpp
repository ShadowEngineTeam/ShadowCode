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
	std::vector<Luau::AstExprGlobal *> called;
	std::vector<Luau::AstExprGlobal *> read;
	std::unordered_set<Luau::AstLocal *> localFunctions;
	std::vector<Luau::AstExprCall *> withText;
	std::vector<Luau::AstExprCall *> withHaxe;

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

	bool visit(Luau::AstStatLocal *node) override
	{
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
		for (Luau::AstExpr *target : node->vars)
		{
			if (auto *global = target->as<Luau::AstExprGlobal>())
			{
				assigned.insert(global->name.value);
				written.push_back(global);
			}
			else
				target->visit(this);
		}
		for (Luau::AstExpr *value : node->values)
			value->visit(this);

		return false;
	}

	bool visit(Luau::AstStatFunction *node) override
	{
		auto *global = node->name->as<Luau::AstExprGlobal>();
		if (global == nullptr)
			return true;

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
		called.push_back(global);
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
						const auto &name = item.key->as<Luau::AstExprConstantString>()->value;
						brought += std::string(name.data, name.size) + ' ';
					}
			add(result, 'H', call->args.data[0]->location, brought);
		}

		auto addMissing = [&](char kind, const std::vector<Luau::AstExprGlobal *> &globals) {
			for (Luau::AstExprGlobal *global : globals)
			{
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
