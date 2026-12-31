#include "GitHttp.h"
#include "GitCommands.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <git2.h>
#include <git2/sys/errors.h>
#include <git2/sys/transport.h>

GitRequest gitRequest = nullptr;

static int (*requestOfHaxe)(const char *, const char *, char *, int, const char *, char **, int *) = nullptr;

void gitUseRequest(int (*request)(const char *url, const char *type, char *body, int size, const char *token, char **answer, int *answerSize))
{
	requestOfHaxe = request;
	gitRequest = [](const std::string &url, const std::string &type, const std::string &body, const std::string &token)
	{
		GitAnswer got;
		char *answer = nullptr;
		int size = 0;
		got.status = requestOfHaxe(url.c_str(), type.c_str(), const_cast<char *>(body.data()), static_cast<int>(body.size()), token.c_str(), &answer, &size);
		if (answer != nullptr)
			got.body.assign(answer, static_cast<size_t>(size));
		free(answer);

		return got;
	};
}

static thread_local std::string problem, token;

std::string takeHttpProblem()
{
	std::string found;
	std::swap(found, problem);

	return found;
}

void setGitToken(const std::string &next)
{
	token = next;
}

/**
 * Git sends everything first and reads the answer after it.
 */
struct Stream : git_smart_subtransport_stream
{
	std::string site, path, type, body, answer;
	size_t position = 0;
	bool wasSent = false;

	int send()
	{
		wasSent = true;
		// The account is only for there
		GitAnswer got = gitRequest == nullptr ? GitAnswer() : gitRequest(site + path, type, body, site.compare(0, 19, "https://github.com/") == 0 ? token : "");
		if (got.status == 200)
		{
			answer = std::move(got.body);
			return 0;
		}

		problem = got.status == 401 || got.status == 403 ? "fatal: Authentication failed for '" + site + "'"
			: got.status == 404 ? "remote: Repository not found.\nfatal: repository '" + site + "' not found"
			: "fatal: unable to access '" + site + "': " + (got.status == 0 ? "Could not read from remote repository, is there internet?" : "The site answered with " + std::to_string(got.status));
		git_error_set_str(GIT_ERROR_HTTP, problem.c_str());

		return -1;
	}
};

static int read(git_smart_subtransport_stream *raw, char *buffer, size_t size, size_t *length)
{
	auto *stream = static_cast<Stream *>(raw);
	if (!stream->wasSent && stream->send() != 0)
		return -1;

	*length = std::min(size, stream->answer.size() - stream->position);
	memcpy(buffer, stream->answer.data() + stream->position, *length);
	stream->position += *length;

	return 0;
}

static int write(git_smart_subtransport_stream *raw, const char *buffer, size_t length)
{
	static_cast<Stream *>(raw)->body.append(buffer, length);

	return 0;
}

static int act(git_smart_subtransport_stream **out, git_smart_subtransport *transport, const char *url, git_smart_service_t action)
{
	auto *stream = new Stream();
	stream->subtransport = transport;
	stream->read = read;
	stream->write = write;
	stream->free = [](git_smart_subtransport_stream *raw) { delete static_cast<Stream *>(raw); };
	stream->site = url;
	while (!stream->site.empty() && stream->site.back() == '/')
		stream->site.pop_back();
	const std::string service = action == GIT_SERVICE_UPLOADPACK_LS || action == GIT_SERVICE_UPLOADPACK ? "git-upload-pack" : "git-receive-pack";
	const bool isList = action == GIT_SERVICE_UPLOADPACK_LS || action == GIT_SERVICE_RECEIVEPACK_LS;
	stream->path = isList ? "/info/refs?service=" + service : "/" + service;
	stream->type = isList ? "" : "application/x-" + service + "-request";
	*out = stream;

	return 0;
}

/**
 * Instead of the one of libgit2, which would need more libraries.
 */
extern "C" int git_smart_subtransport_http(git_smart_subtransport **out, git_transport *, void *)
{
	auto *transport = new git_smart_subtransport();
	transport->action = act;
	transport->close = [](git_smart_subtransport *) { return 0; };
	transport->free = [](git_smart_subtransport *raw) { delete raw; };
	*out = transport;

	return 0;
}

// What libgit2 expects from the parts that are left out
extern "C"
{
	bool git_http__expect_continue = false;

	int git_openssl_stream_global_init(void) { return 0; }

	int git_mbedtls_stream_global_init(void) { return 0; }

	int git_transport_ssh_libssh2_global_init(void) { return 0; }
}
