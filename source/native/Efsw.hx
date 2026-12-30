package native;

import cpp.Callable;
import cpp.ConstCharStar;
import cpp.RawPointer;

typedef EfswWatcher = RawPointer<cpp.Void>;

typedef EfswChangeCallback = Callable<(watcher:EfswWatcher, id:EfswWatchId, folder:ConstCharStar, name:ConstCharStar, action:EfswAction,
		oldName:ConstCharStar, param:RawPointer<cpp.Void>) -> Void>;

typedef EfswMissedCallback = Callable<(watcher:EfswWatcher, id:EfswWatchId, folder:ConstCharStar) -> Void>;

/**
 * Watches folders for changes, on its own thread.
 * https://github.com/SpartanJ/efsw
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('efsw/efsw.h')
extern class Efsw
{
	@:native('efsw_create')
	static function create(genericMode:Int):EfswWatcher;

	@:native('efsw_addwatch_withoptions')
	static function addWatch(watcher:EfswWatcher, folder:ConstCharStar, onChange:EfswChangeCallback, recursive:Int, options:Null<RawPointer<EfswOption>>,
		optionCount:Int, param:Null<RawPointer<cpp.Void>>, onMissed:EfswMissedCallback):EfswWatchId;

	@:native('efsw_watch')
	static function watch(watcher:EfswWatcher):Void;

	@:native('efsw_release')
	static function release(watcher:EfswWatcher):Void;

	@:native('efsw_getlasterror')
	static function getLastError():ConstCharStar;
}

@:include('efsw/efsw.h')
@:native('efsw_watcher_option')
@:structAccess
extern class EfswOption
{
}

/**
 * Negative when the folder can't be watched.
 */
@:include('efsw/efsw.h')
@:native('efsw_watchid')
@:scalar @:coreType @:notNull
extern abstract EfswWatchId from Int to Int
{
}

@:include('efsw/efsw.h')
@:native('efsw_action')
@:scalar @:coreType @:notNull
extern abstract EfswActionType to Int
{
}

typedef EfswAction = EfswActionType;
