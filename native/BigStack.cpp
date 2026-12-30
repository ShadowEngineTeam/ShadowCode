#include "BigStack.h"

#include <cstddef>

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#else
#include <pthread.h>
#endif

static const size_t STACK_SIZE_BYTES = 64 * 1024 * 1024;

struct BigStackCall
{
	void (*job)(void *);
	void *data;
};

#ifdef _WIN32
static unsigned __stdcall start(void *call)
{
	static_cast<BigStackCall *>(call)->job(static_cast<BigStackCall *>(call)->data);
	return 0;
}

bool runWithBigStack(void (*job)(void *), void *data)
{
	BigStackCall call = {job, data};
	uintptr_t thread = _beginthreadex(nullptr, (unsigned)STACK_SIZE_BYTES, start, &call, STACK_SIZE_PARAM_IS_A_RESERVATION, nullptr);
	if (thread == 0)
		return false;
	WaitForSingleObject((HANDLE)thread, INFINITE);
	CloseHandle((HANDLE)thread);
	return true;
}
#else
static void *start(void *call)
{
	static_cast<BigStackCall *>(call)->job(static_cast<BigStackCall *>(call)->data);
	return nullptr;
}

bool runWithBigStack(void (*job)(void *), void *data)
{
	BigStackCall call = {job, data};
	pthread_attr_t attributes;
	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, STACK_SIZE_BYTES);

	pthread_t thread;
	bool started = pthread_create(&thread, &attributes, start, &call) == 0;
	pthread_attr_destroy(&attributes);
	return started && pthread_join(thread, nullptr) == 0;
}
#endif
