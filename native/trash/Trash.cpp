#include "Trash.h"

#ifdef _WIN32
#include <windows.h>
#include <shellapi.h>
#include <shobjidl.h>

#ifndef FOFX_ADDUNDORECORD
#define FOFX_ADDUNDORECORD 0x20000000
#endif
#ifndef FOFX_RECYCLEONDELETE
#define FOFX_RECYCLEONDELETE 0x00080000
#endif

static HRESULT recycle(const wchar_t *path)
{
	IFileOperation *operation = nullptr;
	IShellItem *item = nullptr;
	BOOL isAborted = FALSE;
	HRESULT result = CoCreateInstance(CLSID_FileOperation, nullptr, CLSCTX_ALL, IID_IFileOperation, reinterpret_cast<void **>(&operation));
	if (SUCCEEDED(result))
		result = operation->SetOperationFlags(FOFX_ADDUNDORECORD | FOFX_RECYCLEONDELETE | FOF_SILENT | FOF_NOERRORUI | FOFX_EARLYFAILURE);
	if (SUCCEEDED(result))
		result = SHCreateItemFromParsingName(path, nullptr, IID_IShellItem, reinterpret_cast<void **>(&item));
	if (SUCCEEDED(result))
		result = operation->DeleteItem(item, nullptr);
	if (SUCCEEDED(result))
		result = operation->PerformOperations();
	// It also counts as done when nothing happened
	if (SUCCEEDED(result) && SUCCEEDED(operation->GetAnyOperationsAborted(&isAborted)) && isAborted)
		result = HRESULT_FROM_WIN32(ERROR_CANCELLED);
	if (item != nullptr)
		item->Release();
	if (operation != nullptr)
		operation->Release();

	return result;
}

std::string moveToTrash(const char *path)
{
	std::wstring wide(static_cast<size_t>(MultiByteToWideChar(CP_UTF8, 0, path, -1, nullptr, 0)), L'\0');
	MultiByteToWideChar(CP_UTF8, 0, path, -1, &wide[0], static_cast<int>(wide.size()));
	// The shell doesn't know the other ones
	for (wchar_t &letter : wide)
		if (letter == L'/')
			letter = L'\\';

	HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
	if (SUCCEEDED(result))
	{
		result = recycle(wide.c_str());
		CoUninitialize();
	}
	if (SUCCEEDED(result))
		return "";

	char code[32];
	wsprintfA(code, "Windows error 0x%08lX", static_cast<unsigned long>(result));

	return code;
}
#elif defined(__APPLE__)
#include <objc/message.h>
#include <objc/runtime.h>

/**
 * `[target name:...]`, so this doesn't have to be Objective-C.
 */
template <typename Result, typename... Arguments>
static Result call(id target, const char *name, Arguments... arguments)
{
	return reinterpret_cast<Result (*)(id, SEL, Arguments...)>(objc_msgSend)(target, sel_registerName(name), arguments...);
}

static id find(const char *name)
{
	return reinterpret_cast<id>(objc_getClass(name));
}

std::string moveToTrash(const char *path)
{
	id pool = call<id>(call<id>(find("NSAutoreleasePool"), "alloc"), "init");
	id url = call<id>(find("NSURL"), "fileURLWithPath:", call<id>(find("NSString"), "stringWithUTF8String:", path));
	id error = nullptr;
	std::string problem;
	if (!call<BOOL>(call<id>(find("NSFileManager"), "defaultManager"), "trashItemAtURL:resultingItemURL:error:", url, static_cast<id *>(nullptr), &error))
		problem = error == nullptr ? "unknown error" : call<const char *>(call<id>(error, "localizedDescription"), "UTF8String");
	call<void>(pool, "drain");

	return problem;
}
#else
// The headers of GLib are in another folder on every processor. The window uses the library already.
struct GFile;
struct GError
{
	unsigned domain;
	int code;
	char *message;
};
extern "C"
{
	GFile *g_file_new_for_path(const char *path);
	int g_file_trash(GFile *file, void *cancel, GError **error);
	void g_error_free(GError *error);
	void g_object_unref(void *object);
}

std::string moveToTrash(const char *path)
{
	GFile *file = g_file_new_for_path(path);
	GError *error = nullptr;
	std::string problem;
	if (!g_file_trash(file, nullptr, &error))
	{
		problem = error->message;
		g_error_free(error);
	}
	g_object_unref(file);

	return problem;
}
#endif
