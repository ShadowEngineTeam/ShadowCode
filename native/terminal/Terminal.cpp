#include "Terminal.h"

#include <map>
#include <memory>
#include <mutex>

struct Terminal;

static std::map<int, std::shared_ptr<Terminal>> running;
static std::mutex runningMutex;

static std::shared_ptr<Terminal> get(int id)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	auto found = running.find(id);

	return found == running.end() ? nullptr : found->second;
}

static void add(int id, std::shared_ptr<Terminal> terminal)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	running[id] = std::move(terminal);
}

static void remove(int id)
{
	std::lock_guard<std::mutex> lock(runningMutex);
	running.erase(id);
}

#ifdef _WIN32
#include <windows.h>
#include <string>
#include <thread>
#include <vector>

// Older headers don't have these, and older versions of Windows 10 don't have the functions
typedef HRESULT(WINAPI *CreateConsole)(COORD, HANDLE, HANDLE, DWORD, void **);
typedef HRESULT(WINAPI *ResizeConsole)(void *, COORD);
typedef void(WINAPI *CloseConsole)(void *);
static const DWORD_PTR CONSOLE_ATTRIBUTE = 0x00020016;

template <typename T>
static T find(const char *name)
{
	return reinterpret_cast<T>(reinterpret_cast<void *>(GetProcAddress(GetModuleHandleW(L"kernel32.dll"), name)));
}

struct Terminal
{
	void *console = nullptr;
	HANDLE input = nullptr;
	HANDLE output = nullptr;
	PROCESS_INFORMATION process = {};
	std::thread waiter;

	// Once nothing uses it anymore
	~Terminal()
	{
		for (HANDLE handle : {process.hProcess, process.hThread, input, output})
			if (handle != nullptr)
				CloseHandle(handle);
	}
};

static std::wstring toWide(const char *text)
{
	std::wstring wide(MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0), 0);
	MultiByteToWideChar(CP_UTF8, 0, text, -1, &wide[0], static_cast<int>(wide.size()));

	return wide;
}

int terminalStart(int id, const char *command, const char *folder, int columns, int rows)
{
	auto createConsole = find<CreateConsole>("CreatePseudoConsole");
	if (createConsole == nullptr)
		return 0;

	HANDLE inputRead = nullptr, inputWrite = nullptr, outputRead = nullptr, outputWrite = nullptr;
	if (!CreatePipe(&inputRead, &inputWrite, nullptr, 0))
		return 0;
	if (!CreatePipe(&outputRead, &outputWrite, nullptr, 0))
	{
		CloseHandle(inputRead);
		CloseHandle(inputWrite);
		return 0;
	}

	auto terminal = std::make_shared<Terminal>();
	terminal->input = inputWrite;
	terminal->output = outputRead;
	HRESULT created = createConsole({static_cast<SHORT>(columns), static_cast<SHORT>(rows)}, inputRead, outputWrite, 0, &terminal->console);
	// The console has its own ones now
	CloseHandle(inputRead);
	CloseHandle(outputWrite);

	bool isStarted = false;
	if (SUCCEEDED(created))
	{
		SIZE_T size = 0;
		InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
		std::vector<char> attributes(size);
		STARTUPINFOEXW startup = {};
		startup.StartupInfo.cb = sizeof(startup);
		// Without any, or it would use ours instead of the ones of the terminal
		startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
		startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attributes.data());
		std::wstring line = toWide(command);
		std::wstring directory = toWide(folder);
		if (InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size))
		{
			isStarted = UpdateProcThreadAttribute(startup.lpAttributeList, 0, CONSOLE_ATTRIBUTE, terminal->console, sizeof(void *), nullptr, nullptr)
				&& CreateProcessW(nullptr, &line[0], nullptr, nullptr, FALSE, EXTENDED_STARTUPINFO_PRESENT, nullptr, directory.c_str(), &startup.StartupInfo, &terminal->process);
			DeleteProcThreadAttributeList(startup.lpAttributeList);
		}
		if (!isStarted)
			find<CloseConsole>("ClosePseudoConsole")(terminal->console);
	}
	if (!isStarted)
		return 0;

	// Reading never ends by itself
	terminal->waiter = std::thread([process = terminal->process.hProcess, console = terminal->console]() {
		WaitForSingleObject(process, INFINITE);
		find<CloseConsole>("ClosePseudoConsole")(console);
	});
	add(id, terminal);

	return static_cast<int>(terminal->process.dwProcessId);
}

int terminalRead(int id, char *buffer, int size)
{
	auto terminal = get(id);
	if (!terminal)
		return 0;

	DWORD length = 0;

	return ReadFile(terminal->output, buffer, size, &length, nullptr) ? static_cast<int>(length) : 0;
}

void terminalWrite(int id, const char *data, int size)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	DWORD written = 0;
	for (int i = 0; i < size && WriteFile(terminal->input, data + i, size - i, &written, nullptr); i += written)
		;
}

void terminalResize(int id, int columns, int rows)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	if (WaitForSingleObject(terminal->process.hProcess, 0) == WAIT_TIMEOUT)
		find<ResizeConsole>("ResizePseudoConsole")(terminal->console, {static_cast<SHORT>(columns), static_cast<SHORT>(rows)});
}

void terminalStop(int id)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	TerminateProcess(terminal->process.hProcess, 1);
}

int terminalFree(int id)
{
	auto terminal = get(id);
	if (!terminal)
		return 0;

	terminal->waiter.join();
	DWORD code = 0;
	GetExitCodeProcess(terminal->process.hProcess, &code);
	remove(id);

	return static_cast<int>(code);
}

#else
#include <cerrno>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

extern char **environ;

struct Terminal
{
	int file;
	pid_t process;

	// Once nothing uses it anymore
	~Terminal()
	{
		close(file);
	}
};

int terminalStart(int id, const char *command, const char *folder, int columns, int rows)
{
	// Only a few things are allowed between fork and exec, so all of it is made before
	std::vector<std::string> variables;
	for (char **variable = environ; *variable != nullptr; variable++)
		if (strncmp(*variable, "TERM=", 5) != 0 && strncmp(*variable, "COLORTERM=", 10) != 0 && strncmp(*variable, "SHADOW_CODE", 11) != 0)
			variables.push_back(*variable);
	// Programs started from the Dock of macOS have no language, letters like ş wouldn't work
	if (getenv("LANG") == nullptr && getenv("LC_ALL") == nullptr && getenv("LC_CTYPE") == nullptr)
#ifdef __APPLE__
		variables.push_back("LANG=en_US.UTF-8");
#else
		variables.push_back("LANG=C.UTF-8");
#endif
	variables.push_back("TERM=xterm-256color");
	variables.push_back("COLORTERM=truecolor");
	std::vector<char *> environment;
	for (std::string &variable : variables)
		environment.push_back(&variable[0]);
	environment.push_back(nullptr);
#ifdef __APPLE__
	// Without it programs from Homebrew and such aren't found
	char *arguments[] = {const_cast<char *>(command), const_cast<char *>("-l"), nullptr};
#else
	char *arguments[] = {const_cast<char *>(command), nullptr};
#endif
	const long files = sysconf(_SC_OPEN_MAX);
	const int last = files < 0 || files > 65536 ? 65536 : static_cast<int>(files);

	struct winsize size = {static_cast<unsigned short>(rows), static_cast<unsigned short>(columns), 0, 0};
	int file = -1;
	pid_t process = forkpty(&file, nullptr, nullptr, &size);
	if (process < 0)
		return 0;
	if (process == 0)
	{
		for (int i = 3; i < last; i++)
			close(i);
		sigset_t none;
		sigemptyset(&none);
		sigprocmask(SIG_SETMASK, &none, nullptr);
		for (int number : {SIGINT, SIGQUIT, SIGPIPE, SIGTERM, SIGCHLD, SIGHUP})
			signal(number, SIG_DFL);
		if (chdir(folder) != 0)
			_exit(126);
		environ = environment.data();
		// Can be only a name, like bash
		execvp(command, arguments);
		_exit(127);
	}

	auto terminal = std::make_shared<Terminal>();
	terminal->file = file;
	terminal->process = process;
	add(id, terminal);

	return process;
}

int terminalRead(int id, char *buffer, int size)
{
	auto terminal = get(id);
	if (!terminal)
		return 0;

	ssize_t length;
	do
		length = read(terminal->file, buffer, size);
	while (length < 0 && errno == EINTR);

	return length < 0 ? 0 : static_cast<int>(length);
}

void terminalWrite(int id, const char *data, int size)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	for (int i = 0; i < size;)
	{
		ssize_t length = write(terminal->file, data + i, size - i);
		if (length < 0 && errno != EINTR)
			return;
		if (length > 0)
			i += static_cast<int>(length);
	}
}

void terminalResize(int id, int columns, int rows)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	struct winsize size = {static_cast<unsigned short>(rows), static_cast<unsigned short>(columns), 0, 0};
	ioctl(terminal->file, TIOCSWINSZ, &size);
}

void terminalStop(int id)
{
	auto terminal = get(id);
	if (!terminal)
		return;

	// Everything that was started in it
	kill(-terminal->process, SIGHUP);
	kill(-terminal->process, SIGKILL);
}

int terminalFree(int id)
{
	auto terminal = get(id);
	if (!terminal)
		return 0;

	int status = 0;
	while (waitpid(terminal->process, &status, 0) < 0 && errno == EINTR)
		;
	remove(id);

	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
#endif
