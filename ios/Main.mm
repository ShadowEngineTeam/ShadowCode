#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <pthread.h>

extern "C" const char *hxRunLibrary();
extern "C" void hxcpp_set_top_of_stack();

/**
 * Haxe compiles mods on its own thread, this one is for the rest of the app.
 */
static const size_t STACK_SIZE = 16 * 1024 * 1024;
static const NSTimeInterval CHECK_INTERVAL = 0.05;

/**
 * The page asks for these with `prompt`, the only thing it can wait for an answer from.
 */
static NSString *const PAGE_INTERFACE = @"window.shadowCodeApp = Object.fromEntries(['setKeyboard', 'getClipboard', 'setClipboard', 'setBarColor', 'openProject', 'openMod', 'choose']"
	".map((name) => [name, (...args) => prompt('shadowCodeApp', JSON.stringify([name, ...args]))]));";

static void *runHaxe(void *)
{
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
	NSString *_runningProject;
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
	NSString *project = [last stringForKey:@"project"];
	if (project == nil && [last dataForKey:@"folder"] == nil)
	{
		[self showStart];
		return;
	}

	if (_gameFolder == nil)
		_gameFolder = [self openBookmark:@"game"];
	if (_gameFolder == nil && [last boolForKey:@"usesGame"])
	{
		[self showText:@"Shadow Code needs to use the files of Shadow Engine.\n\nChoose the Shadow Engine folder, it's in \"On My iPhone\" or \"On My iPad\". This is only needed once."];
		[self showButton:@"Choose Folder" action:^{ [self chooseGame]; }];
		return;
	}

	NSString *folder = nil;
	NSString *mod = nil;
	if ([last dataForKey:@"folder"] != nil)
	{
		folder = [self openBookmark:@"folder"].path;
		if (folder == nil)
		{
			[last removeObjectForKey:@"folder"];
			[self openLast];
			return;
		}
	}
	else
	{
		folder = [self.root stringByAppendingPathComponent:project];
		mod = [self.root stringByAppendingPathComponent:[last stringForKey:@"mod"] ?: @""];
	}

	if (_runningProject == nil)
		[self startProject:folder mod:mod];
	else if (![_runningProject isEqualToString:folder])
		[self askForRestart];
}

/**
 * The editor can only have one project, and apps can't start themselves again. Unsaved files have a backup.
 */
- (void)askForRestart
{
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Open Shadow Code Again" message:@"Shadow Code has to close to open something else. It will be there when you open Shadow Code again." preferredStyle:UIAlertControllerStyleAlert];
	[alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		[NSUserDefaults.standardUserDefaults synchronize];
		exit(0);
	}]];
	[self presentViewController:alert animated:YES completion:nil];
}

- (void)showText:(NSString *)text
{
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

/**
 * Has the folders of mods and their code. It's the one of the game once that opened something, and our own without the game.
 */
- (NSString *)root
{
	return _gameFolder != nil ? _gameFolder.path : NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

/**
 * For when it's opened without the game.
 */
- (void)showStart
{
	[self showText:@"Shadow Code\n\nTo edit a mod of Shadow Engine, select it in the editors menu there and open Code Editor. Or start here:"];
	[self showButton:@"New Mod" action:^{ [self askForName]; }];
	[self showButton:@"Open Folder" action:^{ [self choose:YES]; }];

	NSString *projects = [self.root stringByAppendingPathComponent:@"projects"];
	for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:projects error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
	{
		BOOL isFolder = NO;
		if (![name hasPrefix:@"."] && [NSFileManager.defaultManager fileExistsAtPath:[projects stringByAppendingPathComponent:name] isDirectory:&isFolder] && isFolder)
			[self showButton:name action:^{ [self openMod:name]; }];
	}
}

- (void)askForName
{
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Name of the mod" message:nil preferredStyle:UIAlertControllerStyleAlert];
	[alert addTextFieldWithConfigurationHandler:nil];
	[alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	__weak UIAlertController *weakAlert = alert;
	[alert addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		NSString *name = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if (![self openMod:name])
		{
			[self showStart];
			self->_text.text = @"Mods can only have letters, numbers, spaces, - and _ in their name.";
		}
	}]];
	[self presentViewController:alert animated:YES completion:nil];
}

/**
 * A new one gets an example.
 *
 * @return Whether the name can be used.
 */
- (BOOL)openMod:(NSString *)name
{
	if ([name rangeOfString:@"^[\\p{L}\\p{N}_-][\\p{L}\\p{N} ._-]*$" options:NSRegularExpressionSearch].location == NSNotFound)
		return NO;

	NSUserDefaults *last = NSUserDefaults.standardUserDefaults;
	[last removeObjectForKey:@"folder"];
	[last setObject:[@"projects" stringByAppendingPathComponent:name] forKey:@"project"];
	[last setObject:[@"mods" stringByAppendingPathComponent:name] forKey:@"mod"];
	[self openLast];

	return YES;
}

- (NSURL *)openBookmark:(NSString *)name
{
	NSData *data = [NSUserDefaults.standardUserDefaults dataForKey:name];
	if (data == nil)
		return nil;

	BOOL isStale = NO;
	NSURL *folder = [NSURL URLByResolvingBookmarkData:data options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:nil];
	if (folder == nil || ![folder startAccessingSecurityScopedResource])
		return nil;

	if (isStale)
		[self saveBookmark:name folder:folder];

	return folder;
}

- (void)saveBookmark:(NSString *)name folder:(NSURL *)folder
{
	NSData *data = [folder bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
	if (data != nil)
		[NSUserDefaults.standardUserDefaults setObject:data forKey:name];
}

- (void)startProject:(NSString *)project mod:(NSString *)mod
{
	[self showText:@"Starting Shadow Code"];

	NSFileManager *files = NSFileManager.defaultManager;
	NSString *home = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
	NSString *status = [home stringByAppendingPathComponent:@"status"];
	NSString *stubs = [home stringByAppendingPathComponent:@"cppia.zip"];
	[files createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:nil];
	[files createDirectoryAtPath:project withIntermediateDirectories:YES attributes:nil error:nil];
	[files removeItemAtPath:status error:nil];

	// What mods are compiled with, the game puts it there. The one from the last time still works when it's gone, and ours is for when there was none.
	NSData *current = _gameFolder == nil ? nil : [NSData dataWithContentsOfURL:[_gameFolder URLByAppendingPathComponent:@"shadowcode/cppia.zip"]];
	if (current == nil && (_gameFolder == nil || ![files fileExistsAtPath:stubs]))
		current = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"cppia" ofType:@"zip"]];
	[current writeToFile:stubs atomically:YES];

	setenv("SHADOW_CODE_HOME", home.fileSystemRepresentation, 1);
	setenv("SHADOW_CODE_STATUS", status.fileSystemRepresentation, 1);
	setenv("SHADOW_CODE_PROJECT", project.fileSystemRepresentation, 1);
	setenv("SHADOW_CODE_MOD", mod == nil ? "" : mod.fileSystemRepresentation, 1);
	setenv("SHADOW_CODE_STUBS", stubs.fileSystemRepresentation, 1);
	_runningProject = project;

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
	CGFloat covered = CGRectGetMaxY(self.view.bounds) - self.view.safeAreaInsets.bottom - CGRectGetMinY(keyboard);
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
	else if ([name isEqualToString:@"openProject"])
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			[self openProject:call[1]];
		});
	}
	else if ([name isEqualToString:@"openMod"])
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			[self openMod:call[1]];
		});
	}
	else if ([name isEqualToString:@"choose"])
	{
		dispatch_async(dispatch_get_main_queue(), ^{
			[self choose:[call[1] boolValue]];
		});
	}
	finish(result);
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

/**
 * Another mod, or the folder that was chosen in the editor.
 */
- (void)openProject:(NSString *)folder
{
	NSString *projects = [self.root stringByAppendingString:@"/projects/"];
	if ([folder hasPrefix:projects])
	{
		[self openMod:[folder substringFromIndex:projects.length]];
		return;
	}
	if (_chosen != nil && [_chosen.path isEqualToString:folder])
	{
		[self saveBookmark:@"folder" folder:_chosen];
	}
	[self openLast];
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

- (void)showPicker:(UTType *)type
{
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type]];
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
		if (![NSFileManager.defaultManager fileExistsAtPath:[chosen URLByAppendingPathComponent:@"shadowcode/cppia.zip"].path])
		{
			if (isAllowed)
				[chosen stopAccessingSecurityScopedResource];
			[self showText:[NSString stringWithFormat:@"\"%@\" is not the folder of Shadow Engine.\n\nChoose the Shadow Engine folder in \"On My iPhone\" or \"On My iPad\". If it isn't there, open Code Editor in Shadow Engine first.", chosen.lastPathComponent]];
			[self showButton:@"Choose Folder" action:^{ [self chooseGame]; }];
			return;
		}

		_gameFolder = chosen;
		[self saveBookmark:@"game" folder:chosen];
		[self openLast];
		return;
	}

	_chosen = chosen;
	if (_webView == nil)
		[self openProject:chosen.path];
	else
		[self sendChosen:chosen.path];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker
{
	if (!_isChoosingGame && _webView != nil)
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
