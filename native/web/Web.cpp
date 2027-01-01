#include "Web.h"

#include <cerrno>
#include <climits>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>

#include <emscripten.h>
#include <emscripten/syscalls.h>
#include <emscripten/wasmfs.h>
#include <sys/stat.h>
#include <unistd.h>

static const char *PERSIST = "/persist";

static std::mutex s_mutex;
static std::condition_variable s_changed;
static std::deque<WebRequest> s_requests;

extern "C" EMSCRIPTEN_KEEPALIVE void shadowCodeAsk(int client, int isText, int length)
{
	std::string data(length, 0);
	EM_ASM({ HEAPU8.set(Module["request"], $0); }, &data[0]);
	std::lock_guard<std::mutex> lock(s_mutex);
	s_requests.push_back({client, isText != 0, std::move(data)});
	s_changed.notify_one();
}

WebRequest webRead()
{
	std::unique_lock<std::mutex> lock(s_mutex);
	s_changed.wait(lock, [] { return !s_requests.empty(); });
	WebRequest request = std::move(s_requests.front());
	s_requests.pop_front();

	return request;
}

void webSend(int client, bool isText, const char *data, int length)
{
	// The caller waits for the copy
	MAIN_THREAD_EM_ASM({ Module["onAnswer"]($0, !!$1, HEAPU8.slice($2, $2 + $3)); }, client, isText, data, length);
}

void webTell(const char *type, const char *text)
{
	MAIN_THREAD_EM_ASM({ Module["onTell"](UTF8ToString($0), UTF8ToString($1)); }, type, text);
}

// Instead of the one from libc. WasmFS returns "//home" for "/persist/home", it forgets the names of mounted folders, and Haxe wants to go back there.
extern "C" char *getcwd(char *buffer, size_t size)
{
	char path[PATH_MAX] = "";
	int error = __syscall_getcwd(path, sizeof(path));
	std::string fixed = path[0] == '/' && path[1] == '/' ? std::string(PERSIST) + (path + 1) : path;
	if (error < 0 || (buffer && fixed.size() >= size))
	{
		errno = error < 0 ? -error : ERANGE;
		return nullptr;
	}

	return buffer ? strcpy(buffer, fixed.c_str()) : strdup(fixed.c_str());
}

void webMountStorage()
{
	// Lime does the same for the game. In browsers without it the page puts the files there, and keeps them.
	if (!MAIN_THREAD_EM_ASM_INT({ return Module["limeOPFS"] ? 1 : 0; }))
		return;
	wasmfs_create_directory(PERSIST, 0777, wasmfs_create_opfs_backend());
	mkdir("/persist/home", 0777);
	mkdir("/persist/home/web_user", 0777);
	if (access("/persist/home/web_user", W_OK) != 0)
	{
		webTell("error", "The files that the browser keeps could not be opened.");
		return;
	}

	// Not with a link like in the game, Haxe thinks that a file with two paths is two files
	for (const char *name : {"HOME", "SHADOW_CODE_PROJECT", "SHADOW_CODE_MOD"})
	{
		if (const char *path = getenv(name))
			setenv(name, (std::string(PERSIST) + path).c_str(), 1);
	}
}
