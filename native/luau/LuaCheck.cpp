#include "LuaCheck.h"

#include <cstdlib>
#include <cstring>
#include <string>
#include <unordered_set>
#include <vector>

#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/Parser.h"

struct GlobalFinder : Luau::AstVisitor
{
	std::unordered_set<std::string> assigned;
	std::vector<Luau::AstExprGlobal *> called;

	void assign(Luau::AstExpr *target)
	{
		if (auto *global = target->as<Luau::AstExprGlobal>())
			assigned.insert(global->name.value);
	}

	bool visit(Luau::AstStatAssign *node) override
	{
		for (Luau::AstExpr *target : node->vars)
			assign(target);

		return true;
	}

	bool visit(Luau::AstStatFunction *node) override
	{
		assign(node->name);

		return true;
	}

	bool visit(Luau::AstExprCall *node) override
	{
		if (auto *global = node->func->as<Luau::AstExprGlobal>())
			called.push_back(global);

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
		for (Luau::AstExprGlobal *global : finder.called)
			if (finder.assigned.count(global->name.value) == 0)
				add(result, 'C', global->location, global->name.value);
	}

	char *copy = static_cast<char *>(malloc(result.size() + 1));
	if (copy != nullptr)
		memcpy(copy, result.c_str(), result.size() + 1);

	return copy;
}
