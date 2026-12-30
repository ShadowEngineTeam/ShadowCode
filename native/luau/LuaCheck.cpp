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

	bool visit(Luau::AstStatAssign *node) override
	{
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
		auto *global = node->func->as<Luau::AstExprGlobal>();
		if (global == nullptr)
			return true;

		used.insert(global->name.value);
		called.push_back(global);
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
		GlobalFinder finder;
		parsed.root->visit(&finder);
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
