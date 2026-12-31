#pragma once

#include <string>

struct GitAnswer
{
	/**
	 * 0 when the site couldn't be reached.
	 */
	int status = 0;
	std::string body;
};

/**
 * One request, every system has its own way for these.
 *
 * @param type What `body` is, empty for the ones without.
 * @param token The password, empty without an account.
 */
using GitRequest = GitAnswer (*)(const std::string &url, const std::string &type, const std::string &body, const std::string &token);

extern GitRequest gitRequest;

/**
 * What went wrong with the last one, empty when nothing did.
 */
std::string takeHttpProblem();

/**
 * For the next requests of this thread.
 */
void setGitToken(const std::string &token);
