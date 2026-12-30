#include "HaxeThread.h"

#include <condition_variable>
#include <mutex>

#include "libhaxe.h"

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#else
#include <pthread.h>
#endif

static const size_t STACK_SIZE_BYTES = 64 * 1024 * 1024;

struct Job
{
	const std::string *hxml;
	std::string *messages;
	bool success;
	bool done;
};

static std::mutex s_callers;
static std::mutex s_mutex;
static std::condition_variable s_changed;
static Job *s_job = nullptr;

static void work()
{
	haxe_init();

	std::unique_lock<std::mutex> lock(s_mutex);
	while (true)
	{
		s_changed.wait(lock, [] { return s_job != nullptr && !s_job->done; });
		Job *job = s_job;

		lock.unlock();
		char *messages = nullptr;
		job->success = haxe_compile(job->hxml->c_str(), &messages) != 0;
		if (messages != nullptr)
			*job->messages = messages;
		haxe_free(messages);
		lock.lock();

		job->done = true;
		s_changed.notify_all();
	}
}

#ifdef _WIN32
static unsigned __stdcall start(void *)
{
	work();
	return 0;
}

static bool startThread()
{
	uintptr_t thread = _beginthreadex(nullptr, (unsigned)STACK_SIZE_BYTES, start, nullptr, STACK_SIZE_PARAM_IS_A_RESERVATION, nullptr);
	if (thread == 0)
		return false;
	CloseHandle((HANDLE)thread);
	return true;
}
#else
static void *start(void *)
{
	work();
	return nullptr;
}

static bool startThread()
{
	pthread_attr_t attributes;
	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, STACK_SIZE_BYTES);
	pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);

	pthread_t thread;
	bool started = pthread_create(&thread, &attributes, start, nullptr) == 0;
	pthread_attr_destroy(&attributes);
	return started;
}
#endif

bool runHaxe(const std::string &hxml, std::string &messages)
{
	std::lock_guard<std::mutex> caller(s_callers);
	static bool started = startThread();
	if (!started)
	{
		messages = "Haxe could not be started";
		return false;
	}

	Job job = {&hxml, &messages, false, false};
	std::unique_lock<std::mutex> lock(s_mutex);
	s_job = &job;
	s_changed.notify_all();
	s_changed.wait(lock, [&job] { return job.done; });
	s_job = nullptr;

	return job.success;
}
