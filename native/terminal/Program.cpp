#include "Program.h"

#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

struct Program;

static std::map<int, std::shared_ptr<Program>> running;
static std::mutex runningMutex;

static std::shared_ptr<Program> get(int id)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	auto found = running.find(id);

	return found == running.end() ? nullptr : found->second;
}

static void add(int id, std::shared_ptr<Program> program)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	running[id] = std::move(program);
}

static void remove(int id)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	running.erase(id);
}

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#include <windows.h>

struct Program
{
	// Ours are 0, 1 and 2 like the streams, the ones of the program are only open until it started
	HANDLE ours[3] = {};
	HANDLE theirs[3] = {};
	HANDLE process = nullptr;
	HANDLE job = nullptr;
	std::mutex input;

	void closeAll(HANDLE (&handles)[3])
	{
		for (HANDLE &handle : handles)
		{
			if (handle != nullptr)
				CloseHandle(handle);
			handle = nullptr;
		}
	}

	// Once nothing uses it anymore
	~Program()
	{
		closeAll(ours);
		closeAll(theirs);
		for (HANDLE handle : {process, job})
			if (handle != nullptr)
				CloseHandle(handle);
	}
};

static std::wstring widen(const char *text, int size)
{
	std::wstring wide(MultiByteToWideChar(CP_UTF8, 0, text, size, nullptr, 0), L'\0');
	MultiByteToWideChar(CP_UTF8, 0, text, size, &wide[0], static_cast<int>(wide.size()));

	return wide;
}

int programStart(int id, const char *command, const char *folder, const char *environment)
{
	auto program = std::make_shared<Program>();
	for (int i = 0; i < 3; i++)
	{
		HANDLE &reads = i == 0 ? program->theirs[i] : program->ours[i];
		HANDLE &writes = i == 0 ? program->ours[i] : program->theirs[i];
		if (!CreatePipe(&reads, &writes, nullptr, 0) || !SetHandleInformation(program->theirs[i], HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT))
			return 0;
	}

	const char *end = environment;
	while (*end != 0)
		end += strlen(end) + 1;
	std::wstring variables = widen(environment, static_cast<int>(end - environment) + 1);
	std::wstring line = widen(command, -1);
	std::wstring directory = widen(folder, -1);

	// Others that are started at the same time would keep the pipes open
	SIZE_T size = 0;
	InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
	std::vector<char> memory(size);
	STARTUPINFOEXW startup = {};
	startup.StartupInfo.cb = sizeof(startup);
	startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
	startup.StartupInfo.hStdInput = program->theirs[0];
	startup.StartupInfo.hStdOutput = program->theirs[1];
	startup.StartupInfo.hStdError = program->theirs[2];
	startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(memory.data());
	if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size))
		return 0;

	PROCESS_INFORMATION process = {};
	const bool isStarted = UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, program->theirs, sizeof(program->theirs), nullptr, nullptr)
		&& CreateProcessW(nullptr, &line[0], nullptr, nullptr, TRUE, CREATE_NO_WINDOW | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT, &variables[0], directory.c_str(), &startup.StartupInfo, &process);
	DeleteProcThreadAttributeList(startup.lpAttributeList);
	program->closeAll(program->theirs);
	if (!isStarted)
		return 0;

	program->process = process.hProcess;
	program->job = CreateJobObjectW(nullptr, nullptr);
	if (program->job != nullptr)
		AssignProcessToJobObject(program->job, process.hProcess);
	add(id, program);
	ResumeThread(process.hThread);
	CloseHandle(process.hThread);

	return static_cast<int>(process.dwProcessId);
}

int programRead(int id, int stream, char *buffer, int size)
{
	auto program = get(id);
	DWORD length = 0;

	return program && ReadFile(program->ours[stream], buffer, size, &length, nullptr) ? static_cast<int>(length) : 0;
}

void programWrite(int id, const char *data, int size)
{
	auto program = get(id);
	if (!program)
		return;

	std::lock_guard<std::mutex> lock(program->input);
	HANDLE &input = program->ours[0];
	if (size == 0 && input != nullptr)
	{
		CloseHandle(input);
		input = nullptr;
	}
	DWORD length = 0;
	for (int i = 0; i < size && input != nullptr; i += static_cast<int>(length))
		if (!WriteFile(input, data + i, size - i, &length, nullptr))
			return;
}

void programStop(int id)
{
	auto program = get(id);
	if (!program)
		return;

	if (program->job != nullptr)
		TerminateJobObject(program->job, 1);
	TerminateProcess(program->process, 1);
}

int programFree(int id)
{
	auto program = get(id);
	if (!program)
		return 0;

	DWORD code = 0;
	WaitForSingleObject(program->process, INFINITE);
	GetExitCodeProcess(program->process, &code);
	remove(id);

	return static_cast<int>(code);
}
#else
#include <cerrno>
#include <csignal>
#include <fcntl.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

struct Program
{
	// 0, 1 and 2 like the streams, then one that says whether it could be started
	int ours[4] = {-1, -1, -1, -1};
	int theirs[4] = {-1, -1, -1, -1};
	pid_t process = 0;
	std::mutex input;

	void closeAll(int (&files)[4])
	{
		for (int &file : files)
		{
			if (file >= 0)
				close(file);
			file = -1;
		}
	}

	// Once nothing uses it anymore
	~Program()
	{
		closeAll(ours);
		closeAll(theirs);
	}
};

static std::vector<char *> split(const char *texts)
{
	std::vector<char *> all;
	for (const char *text = texts; *text != 0; text += strlen(text) + 1)
		all.push_back(const_cast<char *>(text));
	all.push_back(nullptr);

	return all;
}

int programStart(int id, const char *command, const char *folder, const char *environment)
{
	auto program = std::make_shared<Program>();
	for (int i = 0; i < 4; i++)
	{
		int files[2];
		if (pipe(files) != 0)
			return 0;
		program->ours[i] = files[i == 0 ? 1 : 0];
		program->theirs[i] = files[i == 0 ? 0 : 1];
		// Others that are started at the same time would keep the pipes open
		for (int file : files)
			fcntl(file, F_SETFD, FD_CLOEXEC);
	}

	// Only a few things are allowed between fork and exec, so all of it is made before
	std::vector<char *> arguments = split(command);
	std::vector<char *> variables = split(environment);
	const long files = sysconf(_SC_OPEN_MAX);
	const int last = files < 0 || files > 65536 ? 65536 : static_cast<int>(files);

	pid_t process = fork();
	if (process < 0)
		return 0;
	if (process == 0)
	{
		// It can't ask in the terminal that Shadow Code was started from, and is stopped together with what it starts
		setsid();
		const int problem = program->theirs[3];
		for (int i = 0; i < 3; i++)
			if (dup2(program->theirs[i], i) < 0)
				_exit(127);
		for (int i = 3; i < last; i++)
			if (i != problem)
				close(i);
		sigset_t none;
		sigemptyset(&none);
		sigprocmask(SIG_SETMASK, &none, nullptr);
		for (int number : {SIGINT, SIGQUIT, SIGPIPE, SIGTERM, SIGCHLD, SIGHUP})
			signal(number, SIG_DFL);
		environ = variables.data();
		if (chdir(folder) == 0)
			execvp(arguments[0], arguments.data());
		const char failed = 1;
		_exit(write(problem, &failed, 1) == 1 ? 127 : 126);
	}

	program->process = process;
	program->closeAll(program->theirs);
	char failed;
	ssize_t length;
	do
		length = read(program->ours[3], &failed, 1);
	while (length < 0 && errno == EINTR);
	if (length > 0)
	{
		while (waitpid(process, nullptr, 0) < 0 && errno == EINTR)
			;
		return 0;
	}
	add(id, program);

	return process;
}

int programRead(int id, int stream, char *buffer, int size)
{
	auto program = get(id);
	if (!program)
		return 0;

	ssize_t length;
	do
		length = read(program->ours[stream], buffer, size);
	while (length < 0 && errno == EINTR);

	return length < 0 ? 0 : static_cast<int>(length);
}

void programWrite(int id, const char *data, int size)
{
	auto program = get(id);
	if (!program)
		return;

	std::lock_guard<std::mutex> lock(program->input);
	int &input = program->ours[0];
	if (size == 0 && input >= 0)
	{
		close(input);
		input = -1;
	}
	// It can end without reading everything
	signal(SIGPIPE, SIG_IGN);
	for (int i = 0; i < size && input >= 0;)
	{
		ssize_t length = write(input, data + i, size - i);
		if (length < 0 && errno != EINTR)
			return;
		if (length > 0)
			i += static_cast<int>(length);
	}
}

void programStop(int id)
{
	auto program = get(id);
	if (program)
		kill(-program->process, SIGKILL);
}

int programFree(int id)
{
	auto program = get(id);
	if (!program)
		return 0;

	int status = 0;
	while (waitpid(program->process, &status, 0) < 0 && errno == EINTR)
		;
	remove(id);

	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
#endif
