package files;

import bridge.Bridge;
import cpp.Callable;
import cpp.ConstCharStar;
import cpp.RawPointer;
import cpp.vm.Gc;
import haxe.io.Path;
import native.Efsw;
import sys.FileSystem;
import sys.thread.Lock;
import sys.thread.Mutex;
import sys.thread.Thread;

using StringTools;

/**
 * Tells the client about files that changed inside of a folder.
 */
@:nullSafety
class FileWatcher
{
	/**
	 * Saving a file makes several changes, this groups them.
	 */
	static inline final GROUP_TIME:Float = 0.1;

	/**
	 * On Windows efsw misses a second edit within the same second if the size stays the same,
	 * so updated files get reported once more after this long.
	 */
	static inline final REPEAT_TIME:Float = 1;

	static inline final MAX_CHANGES:Int = 1000;

	static inline final ACTION_DELETE:Int = 2;
	static inline final ACTION_MODIFIED:Int = 3;
	static inline final ACTION_MOVED:Int = 4;

	static final mutex:Mutex = new Mutex();
	static final changed:Lock = new Lock();

	/**
	 * Changed paths, and whether they existed before.
	 */
	static var pending:Map<String, Bool> = [];

	static var missed:Bool = false;

	static var isSending:Bool = false;

	/**
	 * Only the open folder is watched, phones can open another one.
	 */
	static var current:Null<EfswWatcher> = null;

	static final watching:Mutex = new Mutex();

	/**
	 * Whether `sendChanges` was already woken up for the pending changes.
	 */
	static var awake:Bool = false;

	public static function start(root:String):Void
	{
		final isFirst:Bool = !isSending;
		isSending = true;
		Thread.create(() ->
		{
			watching.acquire();
			watch(root);
			watching.release();
			if (isFirst)
				sendChanges();
		});
	}

	static function add(path:String, existedBefore:Bool):Void
	{
		if (isInternal(path.split('/')))
			return;

		mutex.acquire();
		if (!pending.exists(path))
			pending.set(path, existedBefore);
		wakeUp();
		mutex.release();
	}

	/**
	 * Git changes a lot of files, the editor only needs to know when there's a new commit, branch or change to commit.
	 */
	static function isInternal(parts:Array<String>):Bool
	{
		final index:Int = parts.indexOf('.git');

		return index >= 0 && (['objects', 'logs'].contains(parts[index + 1]) || parts[parts.length - 1].endsWith('.lock'));
	}

	static function sendChanges():Void
	{
		var updated:Map<String, {path:String, type:String}> = [];
		while (true)
		{
			if (!changed.wait(updated.iterator().hasNext() ? REPEAT_TIME : null))
			{
				Bridge.emit('fs.changed', [for (change in updated) change]);
				updated = [];
				continue;
			}

			Sys.sleep(GROUP_TIME);

			mutex.acquire();
			final paths:Map<String, Bool> = pending;
			final tooMany:Bool = missed;
			pending = [];
			missed = false;
			awake = false;
			mutex.release();

			final changes:Array<{path:String, type:String}> = [];
			for (path => existedBefore in paths)
			{
				final exists:Bool = FileSystem.exists(path);
				if (existedBefore && !exists)
					changes.push({path: path, type: 'deleted'});
				else if (!existedBefore && exists)
					changes.push({path: path, type: 'added'});
				else if (exists && !FileSystem.isDirectory(path))
				{
					final change:{path:String, type:String} = {path: path, type: 'updated'};
					changes.push(change);
					updated.set(path, change);
				}
			}

			if (tooMany || changes.length > MAX_CHANGES)
				Bridge.emit('fs.missedChanges', null);
			else if (changes.length > 0)
				Bridge.emit('fs.changed', changes);
		}
	}

	static function watch(root:String):Void
	{
		final folder:ConstCharStar = root;

		// Linux goes through every folder here, which can take a while
		Gc.enterGCFreeZone();
		if (current != null)
			Efsw.release(current);
		final watcher:EfswWatcher = Efsw.create(0);
		current = watcher;
		final id:Int = Efsw.addWatch(watcher, folder, Callable.fromStaticFunction(onChange), 1, null, 0, null, Callable.fromStaticFunction(onMissed));
		Efsw.watch(watcher);
		Gc.exitGCFreeZone();

		if (id < 0)
			trace('Could not watch $root: ${Efsw.getLastError().toString()}');
	}

	/**
	 * Called from efsw's thread, which the GC doesn't know until it's attached.
	 */
	@:noDebug
	static function onChange(watcher:EfswWatcher, id:EfswWatchId, folder:ConstCharStar, name:ConstCharStar, action:EfswAction, oldName:ConstCharStar,
			param:RawPointer<cpp.Void>):Void
	{
		untyped __cpp__('::hx::NativeAttach attach');
		addChange(folder, name, action, oldName);
	}

	@:noDebug
	static function onMissed(watcher:EfswWatcher, id:EfswWatchId, folder:ConstCharStar):Void
	{
		untyped __cpp__('::hx::NativeAttach attach');
		addMissed();
	}

	static function addChange(folder:ConstCharStar, name:ConstCharStar, action:Int, oldName:ConstCharStar):Void
	{
		final folder:String = folder.toString();
		if (action == ACTION_MOVED)
			add(Path.join([folder, oldName.toString()]), true);

		add(Path.join([folder, name.toString()]), action == ACTION_DELETE || action == ACTION_MODIFIED);
	}

	static function addMissed():Void
	{
		mutex.acquire();
		missed = true;
		wakeUp();
		mutex.release();
	}

	static function wakeUp():Void
	{
		if (awake)
			return;

		awake = true;
		changed.release();
	}
}
