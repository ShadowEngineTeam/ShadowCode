package window;

import bridge.Bridge;
import haxe.io.Bytes;
import sys.thread.Thread;
import webview.WebView;

/**
 * Moves the title bar into the window itself on Windows
 */
@:nullSafety
#if windows
@:cppInclude('windows.h')
@:cppInclude('WebView2.h')
@:cppNamespaceCode('
static HWND s_window = NULL;
static WNDPROC s_originalProc = NULL;
static bool s_customFrame = false;

static HANDLE s_closeEvent = CreateEventW(NULL, FALSE, FALSE, NULL);
static volatile bool s_askBeforeClosing = false;
static volatile ULONGLONG s_closeAsked = 0;

static LRESULT CALLBACK frameProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam)
{
	if (msg == WM_CLOSE && s_askBeforeClosing)
	{
		// Closes anyway if the editor froze and never saw the first question
		bool frozen = s_closeAsked != 0 && GetTickCount64() - s_closeAsked > 3000;
		if (!frozen)
		{
			if (s_closeAsked == 0)
				s_closeAsked = GetTickCount64();
			SetEvent(s_closeEvent);
			return 0;
		}
	}

	if (msg == WM_NCCALCSIZE && wParam && s_customFrame)
	{
		// Keeps the invisible resize borders, only the title bar goes away
		RECT &rect = ((NCCALCSIZE_PARAMS *)lParam)->rgrc[0];
		LONG top = rect.top;
		LRESULT result = CallWindowProcW(s_originalProc, hwnd, msg, wParam, lParam);
		if (result != 0)
			return result;

		// Maximized windows are bigger than the screen by the size of their border
		if (IsZoomed(hwnd))
		{
			UINT dpi = GetDpiForWindow(hwnd);
			top += GetSystemMetricsForDpi(SM_CYFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
		}
		rect.top = top;
		return 0;
	}
	return CallWindowProcW(s_originalProc, hwnd, msg, wParam, lParam);
}

static void waitForCloseEvent()
{
	::hx::AutoGCFreeZone freeZone;
	WaitForSingleObject(s_closeEvent, INFINITE);
}

static void focusWindow()
{
	if (IsIconic(s_window))
		ShowWindow(s_window, SW_RESTORE);
	SetForegroundWindow(s_window);
}

static void installProc()
{
	s_originalProc = (WNDPROC)SetWindowLongPtrW(s_window, GWLP_WNDPROC, (LONG_PTR)frameProc);
	SetWindowPos(s_window, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

static bool enableDragRegions(void *controllerHandle)
{
	ICoreWebView2Controller *controller = (ICoreWebView2Controller *)controllerHandle;
	ICoreWebView2 *view = NULL;
	ICoreWebView2Settings *settings = NULL;
	ICoreWebView2Settings9 *settings9 = NULL;
	bool enabled = false;

	if (controller && SUCCEEDED(controller->get_CoreWebView2(&view)) && view
		&& SUCCEEDED(view->get_Settings(&settings)) && settings
		&& SUCCEEDED(settings->QueryInterface(__uuidof(ICoreWebView2Settings9), (void **)&settings9)) && settings9)
		enabled = SUCCEEDED(settings9->put_IsNonClientRegionSupportEnabled(TRUE));

	if (settings9)
		settings9->Release();
	if (settings)
		settings->Release();
	if (view)
		view->Release();
	return enabled;
}

static void setIcon(const unsigned char *png, int length)
{
	for (int kind : {ICON_SMALL, ICON_BIG})
	{
		int size = GetSystemMetrics(kind == ICON_SMALL ? SM_CXSMICON : SM_CXICON);
		HICON icon = CreateIconFromResourceEx((PBYTE)png, length, TRUE, 0x00030000, size, size, LR_DEFAULTCOLOR);
		if (icon)
			SendMessageW(s_window, WM_SETICON, kind, (LPARAM)icon);
	}
}
')
#end
class WindowFrame
{
	/**
	 * Wether the title bar was changed to ours.
	 */
	public static var custom(default, null):Bool = false;

	public static function init(webview:WebView, icon:Null<Bytes>):Void
	{
		#if windows
		final window:WindowPtr = webview.getWindow();
		untyped __cpp__('s_window = (HWND)({0}.ptr)', window);

		if (icon != null)
			untyped __cpp__('setIcon((const unsigned char *)&({0}->b[0]), {0}->length)', icon);

		final controller:WindowPtr = webview.getNativeHandle(WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER);
		custom = untyped __cpp__('s_customFrame = enableDragRegions({0}.ptr)', controller);
		untyped __cpp__('installProc()');
		Thread.create(waitForClose);
		#end
	}

	public static function registerHandlers():Void
	{
		Bridge.register('window.state', (_, _) -> {customFrame: custom, maximized: isMaximized()});
		Bridge.register('window.focus', (_, _) -> {focused: focus()});
		#if windows
		Bridge.register('window.minimize', (_, _) -> post(untyped __cpp__('SC_MINIMIZE')));
		Bridge.register('window.toggleMaximize', (_, _) -> isMaximized() ? post(untyped __cpp__('SC_RESTORE')) : post(untyped __cpp__('SC_MAXIMIZE')));
		Bridge.register('window.close', (_, _) -> post(untyped __cpp__('SC_CLOSE')));
		Bridge.register('window.askBeforeClosing', (_, _) ->
		{
			untyped __cpp__('s_askBeforeClosing = true');
			return null;
		});
		Bridge.register('window.closeSeen', (_, _) ->
		{
			untyped __cpp__('s_closeAsked = 0');
			return null;
		});
		Bridge.register('window.closeNow', (_, _) -> closeNow());
		Bridge.register('window.resizeTop', (_, _) -> post(untyped __cpp__('SC_SIZE + WMSZ_TOP')));
		#end
	}

	static function isMaximized():Bool
	{
		#if windows
		return untyped __cpp__('s_window != NULL && IsZoomed(s_window)');
		#else
		return false;
		#end
	}

	/**
	 * @return Whether that's possible here.
	 */
	static function focus():Bool
	{
		#if windows
		untyped __cpp__('focusWindow()');

		return true;
		#else
		return false;
		#end
	}

	#if windows
	static function waitForClose():Void
	{
		while (true)
		{
			untyped __cpp__('waitForCloseEvent()');

			if (Bridge.hasConnections())
				Bridge.emit('window.closeAsked', null);
			else
				closeNow();
		}
	}

	static function closeNow():Dynamic
	{
		untyped __cpp__('s_askBeforeClosing = false; PostMessageW(s_window, WM_CLOSE, 0, 0)');

		return null;
	}

	static function post(command:Int):Dynamic
	{
		untyped __cpp__('if (s_window) PostMessageW(s_window, WM_SYSCOMMAND, {0}, 0)', command);

		return null;
	}
	#end
}
