#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <pthread.h>

#include "../native/git/GitHttp.h"

extern "C" const char *hxRunLibrary();
extern "C" void hxcpp_set_top_of_stack();

/**
 * Haxe compiles mods on its own thread, this one is for the rest of the app.
 */
static const size_t STACK_SIZE = 16 * 1024 * 1024;
static const NSTimeInterval CHECK_INTERVAL = 0.05;
static const NSUInteger MAX_FOLDERS = 8;

/**
 * The page asks for these with `prompt`, the only thing it can wait for an answer from.
 */
static NSString *const PAGE_INTERFACE = @"window.shadowCodeApp = Object.fromEntries(['setKeyboard', 'getClipboard', 'setClipboard', 'setBarColor', 'getRoot', 'getLast', 'remember', 'choose', 'saveAs', 'login']"
	".map((name) => [name, (...args) => prompt('shadowCodeApp', JSON.stringify([name, ...args]))]));";

/**
 * The internet for Git, waits for the answer.
 */
static GitAnswer requestForGit(const std::string &url, const std::string &type, const std::string &body, const std::string &token)
{
	@autoreleasepool
	{
		NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@(url.c_str())]];
		request.timeoutInterval = 120;
		request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
		[request setValue:@"git/2.43.0 (Shadow Code)" forHTTPHeaderField:@"User-Agent"];
		if (!token.empty())
			[request setValue:[@"Basic " stringByAppendingString:[[[@"x-access-token:" stringByAppendingString:@(token.c_str())] dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]] forHTTPHeaderField:@"Authorization"];
		if (!type.empty())
		{
			request.HTTPMethod = @"POST";
			request.HTTPBody = [NSData dataWithBytes:body.data() length:body.size()];
			[request setValue:@(type.c_str()) forHTTPHeaderField:@"Content-Type"];
		}

		__block GitAnswer answer;
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		[[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
			if (error == nil)
			{
				answer.status = static_cast<int>(((NSHTTPURLResponse *)response).statusCode);
				answer.body.assign(static_cast<const char *>(data.bytes), data.length);
			}
			dispatch_semaphore_signal(done);
		}] resume];
		dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);

		return answer;
	}
}

static void *runHaxe(void *)
{
	gitRequest = requestForGit;
	hxcpp_set_top_of_stack();
	const char *error = hxRunLibrary();
	if (error != nullptr)
		NSLog(@"Shadow Code stopped: %s", error);

	return nullptr;
}

/**
 * The keyboard only opens when the page asks for it right while something is tapped, and the editor does a bit later.
 */
static void allowKeyboard()
{
	Class content = NSClassFromString(@"WKContentView");
	SEL selector = NSSelectorFromString(@"_elementDidFocus:userIsInteracting:blurPreviousNode:activityStateChanges:userObject:");
	Method method = class_getInstanceMethod(content, selector);
	if (method == nullptr)
		return;

	using Focus = void (*)(id, SEL, void *, BOOL, BOOL, NSUInteger, id);
	Focus original = (Focus)method_getImplementation(method);
	method_setImplementation(method, imp_implementationWithBlock(^(id view, void *element, BOOL isInteracting, BOOL blurPrevious, NSUInteger changes, id object) {
		original(view, selector, element, YES, blurPrevious, changes, object);
	}));
}

/**
 * What has the text fields of the page.
 */
static UIView *contentView(WKWebView *webView)
{
	for (UIView *view in webView.scrollView.subviews)
		if ([view isKindOfClass:NSClassFromString(@"WKContentView")])
			return view;

	return nil;
}

/**
 * iOS puts a bar with arrows on top of the keyboard, the editor has its own.
 */
static void hideKeyboardBar(WKWebView *webView)
{
	UIView *view = contentView(webView);
	if (view == nil)
		return;

	Class type = objc_allocateClassPair(view.class, "ShadowCodeContentView", 0);
	class_addMethod(type, @selector(inputAccessoryView), imp_implementationWithBlock(^id(id) { return nil; }), "@@:");
	objc_registerClassPair(type);
	object_setClass(view, type);
}

@interface EditorController : UIViewController <WKUIDelegate, WKNavigationDelegate, UIDocumentPickerDelegate>
- (void)openAddress:(NSURL *)address;
- (void)openLast;
@end

@implementation EditorController
{
	UIStackView *_stack;
	UILabel *_text;
	WKWebView *_webView;
	NSLayoutConstraint *_bottom;
	NSURL *_gameFolder;
	NSURL *_chosen;
	BOOL _isRunning;
	BOOL _isChoosingGame;
	BOOL _hasDarkText;
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor colorWithRed:0x18 / 255.0 green:0x18 / 255.0 blue:0x18 / 255.0 alpha:1];

	_text = [UILabel new];
	_text.numberOfLines = 0;
	_text.textAlignment = NSTextAlignmentCenter;
	_text.textColor = UIColor.lightGrayColor;

	_stack = [[UIStackView alloc] initWithArrangedSubviews:@[_text]];
	_stack.axis = UILayoutConstraintAxisVertical;
	_stack.spacing = 20;
	_stack.translatesAutoresizingMaskIntoConstraints = NO;
	UIScrollView *scroll = [UIScrollView new];
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[scroll addSubview:_stack];
	[self.view addSubview:scroll];
	UILayoutGuide *area = self.view.safeAreaLayoutGuide;
	NSLayoutConstraint *center = [_stack.centerYAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerYAnchor];
	center.priority = UILayoutPriorityDefaultLow;
	[NSLayoutConstraint activateConstraints:@[
		[scroll.topAnchor constraintEqualToAnchor:area.topAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:area.bottomAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:area.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:area.trailingAnchor],
		[_stack.topAnchor constraintGreaterThanOrEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
		[_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
		[_stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:24],
		[_stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-24],
		center
	]];

	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardChanged:) name:UIKeyboardWillChangeFrameNotification object:nil];
}

- (UIStatusBarStyle)preferredStatusBarStyle
{
	return _hasDarkText ? UIStatusBarStyleDarkContent : UIStatusBarStyleLightContent;
}

/**
 * shadowcode://open?project=folder&mod=folder, from Shadow Engine.
 */
- (void)openAddress:(NSURL *)address
{
	NSUserDefaults *last = NSUserDefaults.standardUserDefaults;
	for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:address resolvingAgainstBaseURL:NO].queryItems)
	{
		// The game's own path of its folder can't be used here, and changes with every update
		NSRange documents = [item.value rangeOfString:@"/Documents/"];
		if (documents.location != NSNotFound && ([item.name isEqualToString:@"project"] || [item.name isEqualToString:@"mod"]))
			[last setObject:[item.value substringFromIndex:NSMaxRange(documents)] forKey:item.name];
	}
	[last removeObjectForKey:@"folder"];
	[last setBool:YES forKey:@"usesGame"];
	[self openLast];
}

- (void)openLast
{
	NSUserDefaults *last = NSUserDefaults.standardUserDefaults;
	if (_gameFolder == nil)
		_gameFolder = [self openBookmark:[last dataForKey:@"game"]];
	if (_gameFolder == nil && [last boolForKey:@"usesGame"] && [last stringForKey:@"project"] != nil)
	{
		[self showText:@"Shadow Code needs to use the files of Shadow Engine.\n\nChoose the Shadow Engine folder, it's in \"On My iPhone\" or \"On My iPad\". This is only needed once."];
		[self showButtons];
		return;
	}

	[self copyStubs];
	if (!_isRunning)
	{
		// Folders from outside of the app have to be allowed again each time
		for (NSData *data in [last arrayForKey:@"folders"])
			[self openBookmark:data];
		[self start];
		return;
	}

	// The page asks for it itself when it's still loading
	_webView.hidden = NO;
	[_webView evaluateJavaScript:@"window.shadowCodeOpen && window.shadowCodeOpen()" completionHandler:nil];
}

/**
 * The folder and mod that should be open, both are empty when there is none.
 */
- (NSArray<NSString *> *)last
{
	NSUserDefaults *last = NSUserDefaults.standardUserDefaults;
	NSString *project = [last stringForKey:@"project"];
	NSString *mod = [last stringForKey:@"mod"] ?: @"";
	if (project != nil)
		return @[[self.root stringByAppendingPathComponent:project], mod.length == 0 ? @"" : [self.root stringByAppendingPathComponent:mod]];

	NSString *folder = [last stringForKey:@"folder"];
	if (folder == nil || ![NSFileManager.defaultManager isWritableFileAtPath:folder])
		return @[@"", @""];

	return @[folder, mod];
}

/**
 * The path of the app's own folder changes with updates, so what's in there is saved without it.
 */
- (void)remember:(NSString *)folder mod:(NSString *)mod
{
	NSUserDefaults *last = NSUserDefaults.standardUserDefaults;
	NSString *start = [self.root stringByAppendingString:@"/"];
	BOOL isInside = [folder hasPrefix:start] && (mod.length == 0 || [mod hasPrefix:start]);
	[last setObject:isInside ? [folder substringFromIndex:start.length] : nil forKey:@"project"];
	[last setObject:isInside ? nil : folder forKey:@"folder"];
	[last setObject:isInside && mod.length > 0 ? [mod substringFromIndex:start.length] : mod forKey:@"mod"];

	if (_chosen == nil || ![_chosen.path isEqualToString:folder])
		return;

	NSData *bookmark = [self makeBookmark:_chosen];
	if (bookmark == nil)
		return;

	NSMutableArray<NSData *> *folders = [NSMutableArray arrayWithObject:bookmark];
	for (NSData *other in [last arrayForKey:@"folders"])
		if (folders.count < MAX_FOLDERS && ![other isEqualToData:bookmark])
			[folders addObject:other];
	[last setObject:folders forKey:@"folders"];
}

- (void)showText:(NSString *)text
{
	_webView.hidden = YES;
	_text.text = text;
	for (UIView *view in _stack.arrangedSubviews)
		if (view != _text)
			[view removeFromSuperview];
}

- (void)showButton:(NSString *)name action:(void (^)(void))action
{
	UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
	button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
	[button setTitle:name forState:UIControlStateNormal];
	[button addAction:[UIAction actionWithHandler:^(UIAction *) { action(); }] forControlEvents:UIControlEventTouchUpInside];
	[_stack addArrangedSubview:button];
}

- (void)showButtons
{
	[self showButton:@"Choose Folder" action:^{ [self chooseGame]; }];
	[self showButton:@"Continue Without It" action:^{
		for (NSString *name in @[@"usesGame", @"project", @"mod"])
			[NSUserDefaults.standardUserDefaults removeObjectForKey:name];
		[self openLast];
	}];
}

/**
 * Has the folders of mods and their code. It's the one of the game once that opened something, and our own without the game.
 */
- (NSString *)root
{
	return _gameFolder != nil ? _gameFolder.path : NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

- (NSURL *)openBookmark:(NSData *)data
{
	if (data == nil)
		return nil;

	NSURL *folder = [NSURL URLByResolvingBookmarkData:data options:0 relativeToURL:nil bookmarkDataIsStale:nil error:nil];

	return [folder startAccessingSecurityScopedResource] ? folder : nil;
}

- (NSData *)makeBookmark:(NSURL *)folder
{
	return [folder bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
}

/**
 * What mods are compiled with, the game puts it there. The one from the last time still works when it's gone, and ours is for when there was none.
 */
- (void)copyStubs
{
	NSFileManager *files = NSFileManager.defaultManager;
	[files createDirectoryAtPath:self.home withIntermediateDirectories:YES attributes:nil error:nil];
	NSData *current = _gameFolder == nil ? nil : [NSData dataWithContentsOfURL:[_gameFolder URLByAppendingPathComponent:@"shadowcode/classes.zip"]];
	if (current == nil && (_gameFolder == nil || ![files fileExistsAtPath:self.stubs]))
		current = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"classes" ofType:@"zip"]];
	[current writeToFile:self.stubs atomically:YES];
}

- (NSString *)home
{
	return NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
}

- (NSString *)stubs
{
	return [self.home stringByAppendingPathComponent:@"classes.zip"];
}

- (void)start
{
	[self showText:@""];

	NSString *status = [self.home stringByAppendingPathComponent:@"status"];
	[NSFileManager.defaultManager removeItemAtPath:status error:nil];
	NSString *project = self.last[0];
	if (project.length > 0)
		[NSFileManager.defaultManager createDirectoryAtPath:project withIntermediateDirectories:YES attributes:nil error:nil];

	setenv("SHADOW_CODE_HOME", self.home.UTF8String, 1);
	setenv("SHADOW_CODE_STATUS", status.UTF8String, 1);
	setenv("SHADOW_CODE_PROJECT", project.UTF8String, 1);
	setenv("SHADOW_CODE_MOD", self.last[1].UTF8String, 1);
	setenv("SHADOW_CODE_STUBS", self.stubs.UTF8String, 1);
	_isRunning = YES;

	pthread_t thread;
	pthread_attr_t attributes;
	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, STACK_SIZE);
	pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
	pthread_create(&thread, &attributes, runHaxe, nullptr);
	pthread_attr_destroy(&attributes);

	[self waitForStatus:status];
}

/**
 * Shadow Code writes the address of the page there, or what went wrong.
 */
- (void)waitForStatus:(NSString *)file
{
	NSString *status = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
	NSRange line = status == nil ? NSMakeRange(NSNotFound, 0) : [status rangeOfString:@"\n"];
	if (line.location == NSNotFound)
	{
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(CHECK_INTERVAL * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			[self waitForStatus:file];
		});
		return;
	}

	NSString *content = [status substringFromIndex:NSMaxRange(line)];
	if ([[status substringToIndex:line.location] isEqualToString:@"url"])
		[self showPage:[NSURL URLWithString:content]];
	else
		[self showText:content];
}

- (void)showPage:(NSURL *)address
{
	allowKeyboard();

	WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
	// For the sounds of extensions
	configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
	configuration.allowsInlineMediaPlayback = YES;
	[configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:PAGE_INTERFACE injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

	_webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:configuration];
	_webView.UIDelegate = self;
	_webView.navigationDelegate = self;
	_webView.opaque = NO;
	_webView.backgroundColor = UIColor.clearColor;
	_webView.scrollView.scrollEnabled = NO;
	_webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
	_webView.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:_webView];
	hideKeyboardBar(_webView);

	// Not behind the notch or the keyboard
	UILayoutGuide *area = self.view.safeAreaLayoutGuide;
	_bottom = [_webView.bottomAnchor constraintEqualToAnchor:area.bottomAnchor];
	[NSLayoutConstraint activateConstraints:@[
		[_webView.topAnchor constraintEqualToAnchor:area.topAnchor],
		[_webView.leadingAnchor constraintEqualToAnchor:area.leadingAnchor],
		[_webView.trailingAnchor constraintEqualToAnchor:area.trailingAnchor],
		_bottom
	]];
	[_webView loadRequest:[NSURLRequest requestWithURL:address]];
}

- (void)keyboardChanged:(NSNotification *)notification
{
	CGRect keyboard = [self.view convertRect:[notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
	// It has no size when the keyboard of another view goes away, like the one of the file dialog
	CGRect overlap = CGRectIntersection(self.view.bounds, keyboard);
	CGFloat covered = CGRectIsEmpty(overlap) ? 0 : CGRectGetMaxY(self.view.bounds) - self.view.safeAreaInsets.bottom - CGRectGetMinY(overlap);
	_bottom.constant = -MAX(0, covered);
	[self.view layoutIfNeeded];
	// iOS moves the page to the text field by itself, but it has room already
	_webView.scrollView.contentOffset = CGPointZero;
}

- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))finish
{
	NSArray *call = [NSJSONSerialization JSONObjectWithData:[text ?: @"" dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
	if (!frame.isMainFrame || ![prompt isEqualToString:@"shadowCodeApp"] || ![call isKindOfClass:NSArray.class] || call.count == 0)
	{
		finish(nil);
		return;
	}

	NSString *name = call[0];
	NSString *result = @"";
	if ([name isEqualToString:@"getClipboard"])
	{
		result = UIPasteboard.generalPasteboard.string ?: @"";
	}
	else if ([name isEqualToString:@"setClipboard"])
	{
		UIPasteboard.generalPasteboard.string = call[1];
	}
	else if ([name isEqualToString:@"setKeyboard"])
	{
		// It opens from focusing the text field, but that can have the focus already
		if ([call[1] boolValue])
			[contentView(_webView) becomeFirstResponder];
		else
			[_webView endEditing:YES];
	}
	else if ([name isEqualToString:@"setBarColor"])
	{
		[self showBarColor:call[1]];
	}
	else if ([name isEqualToString:@"getRoot"])
	{
		result = self.root;
	}
	else if ([name isEqualToString:@"getLast"])
	{
		result = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:self.last options:0 error:nil] encoding:NSUTF8StringEncoding];
	}
	else if ([name isEqualToString:@"remember"])
	{
		[self remember:call[1] mod:call[2]];
	}
	else if ([name isEqualToString:@"choose"])
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			[self choose:[call[1] boolValue]];
		});
	}
	else if ([name isEqualToString:@"saveAs"])
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			[self saveAs:call[1]];
		});
	}
	else if ([name isEqualToString:@"login"])
	{
		[self login:call[1] path:call[2] body:call[3]];
	}
	finish(result);
}

/**
 * GitHub doesn't let pages use its login.
 */
- (void)login:(NSNumber *)number path:(NSString *)path body:(NSString *)body
{
	NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[@"https://github.com/login/" stringByAppendingString:path]]];
	request.HTTPMethod = @"POST";
	request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
	request.timeoutInterval = 15;
	[request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
	[request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
	[[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
		NSString *text = data == nil || error != nil ? nil : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
		dispatch_async(dispatch_get_main_queue(), ^{
			[self->_webView callAsyncJavaScript:@"window.shadowCodeLogin(id, text)" arguments:@{@"id": number, @"text": text ?: NSNull.null} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
		});
	}] resume];
}

- (void)showBarColor:(NSString *)text
{
	unsigned int color = 0;
	if (text.length < 7 || ![[NSScanner scannerWithString:[text substringWithRange:NSMakeRange(1, 6)]] scanHexInt:&color])
		return;

	CGFloat red = ((color >> 16) & 0xFF) / 255.0, green = ((color >> 8) & 0xFF) / 255.0, blue = (color & 0xFF) / 255.0;
	self.view.backgroundColor = [UIColor colorWithRed:red green:green blue:blue alpha:1];
	_hasDarkText = 0.299 * red + 0.587 * green + 0.114 * blue > 0.6;
	[self setNeedsStatusBarAppearanceUpdate];
}

- (void)chooseGame
{
	_isChoosingGame = YES;
	[self showPicker:UTTypeFolder];
}

- (void)choose:(BOOL)isFolder
{
	_isChoosingGame = NO;
	[self showPicker:isFolder ? UTTypeFolder : UTTypeItem];
}

/**
 * It can only copy a file to where the user wants, so that's an empty one for the editor to fill.
 */
- (void)saveAs:(NSString *)name
{
	_isChoosingGame = NO;
	NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name.lastPathComponent]];
	if (![NSData.data writeToURL:file atomically:NO])
	{
		[self sendChosen:nil];
		return;
	}

	[self openPicker:[[UIDocumentPickerViewController alloc] initForExportingURLs:@[file] asCopy:YES]];
}

- (void)showPicker:(UTType *)type
{
	[self openPicker:[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type]]];
}

- (void)openPicker:(UIDocumentPickerViewController *)picker
{
	picker.delegate = self;
	[self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)addresses
{
	NSURL *chosen = addresses.firstObject;
	// Stays allowed until the app closes, Haxe can need the files at any time
	BOOL isAllowed = [chosen startAccessingSecurityScopedResource];
	if (_isChoosingGame)
	{
		if (![NSFileManager.defaultManager fileExistsAtPath:[chosen URLByAppendingPathComponent:@"shadowcode/classes.zip"].path])
		{
			if (isAllowed)
				[chosen stopAccessingSecurityScopedResource];
			[self showText:[NSString stringWithFormat:@"\"%@\" is not the folder of Shadow Engine.\n\nChoose the Shadow Engine folder in \"On My iPhone\" or \"On My iPad\". If it isn't there, open Code Editor in Shadow Engine first.", chosen.lastPathComponent]];
			[self showButtons];
			return;
		}

		_gameFolder = chosen;
		[NSUserDefaults.standardUserDefaults setObject:[self makeBookmark:chosen] forKey:@"game"];
		[self openLast];
		return;
	}

	_chosen = chosen;
	[self sendChosen:chosen.path];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker
{
	if (!_isChoosingGame)
		[self sendChosen:nil];
}

- (void)sendChosen:(NSString *)path
{
	[_webView callAsyncJavaScript:@"window.shadowCodeChosen(path)" arguments:@{@"path": path ?: NSNull.null} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}

/**
 * Links open in the browser.
 */
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide
{
	NSURL *address = action.request.URL;
	BOOL isOutside = [address.scheme hasPrefix:@"http"] && ![address.host isEqualToString:@"127.0.0.1"];
	if (isOutside && (action.targetFrame == nil || action.targetFrame.isMainFrame))
	{
		[UIApplication.sharedApplication openURL:address options:@{} completionHandler:nil];
		decide(WKNavigationActionPolicyCancel);
		return;
	}

	decide(WKNavigationActionPolicyAllow);
}

/**
 * iOS can stop the page while the app is in the background.
 */
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
	[webView reload];
}

@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
	EditorController *editor = [EditorController new];
	self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
	self.window.rootViewController = editor;
	[self.window makeKeyAndVisible];

	NSURL *address = options.URLContexts.anyObject.URL;
	if (address != nil)
		[editor openAddress:address];
	else
		[editor openLast];
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts
{
	[(EditorController *)self.window.rootViewController openAddress:contexts.anyObject.URL];
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate
@end

int main(int argc, char *argv[])
{
	@autoreleasepool
	{
		return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
	}
}
