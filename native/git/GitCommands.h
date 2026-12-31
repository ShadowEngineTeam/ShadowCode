#pragma once

#include <functional>
#include <map>
#include <string>
#include <vector>

/**
 * What the Git extension uses of git, answered by libgit2. So nobody has to install git, and it works on phones.
 */
struct GitCommand
{
	/**
	 * Without the name of the program.
	 */
	std::vector<std::string> args;
	std::string folder;
	std::map<std::string, std::string> environment;
	std::string input;
	/**
	 * For https, sent as the password. Empty without an account.
	 */
	std::string token;
};

struct GitResult
{
	int code = 0;
	std::string output;
	std::string errors;
};

/**
 * @param home Where the settings of the user are, every command has to use the same.
 */
GitResult runGit(const GitCommand &command, const std::string &home);

/**
 * How computers reach GitHub, see source/project/Git.hx.
 */
void gitUseRequest(int (*request)(const char *url, const char *type, char *body, int size, const char *token, char **answer, int *answerSize));

/**
 * The same for Haxe. Every argument and variable ends with a 0, the last one with two.
 *
 * @param output What the command said, `free` it. The same for `errors`.
 * @return What it ended with.
 */
int gitRun(const char *args, const char *folder, const char *environment, const char *input, int inputSize, const char *token, const char *home, char **output, int *outputSize, char **errors, int *errorsSize);
