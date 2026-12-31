package window;

import bridge.Bridge;
import bridge.FileHandlers;
import cpp.ConstCharStar;
import cpp.vm.Gc;
import haxe.io.Path;
import native.TinyFileDialogs;
import sys.thread.Mutex;

using StringTools;

/**
 * The file dialogs of the system, for computers. Phones have their own.
 */
@:nullSafety
class FileDialogs
{
	/**
	 * Every one keeps a worker of the bridge busy.
	 */
	static final mutex:Mutex = new Mutex();

	public static function registerHandlers():Void
	{
		Bridge.register('dialog.choose', (params, _) -> choose(params.save, params.path));
	}

	/**
	 * @return Null when there is none, Linux needs `zenity` or `kdialog`.
	 */
	static function choose(save:Bool, path:String):Null<{path:Null<String>}>
	{
		if (!mutex.tryAcquire())
			return {path: null};

		final query:ConstCharStar = 'tinyfd_query';
		if (untyped __cpp__('tinyfd_saveFileDialog({0}, nullptr, 0, nullptr, nullptr) == nullptr', query))
		{
			mutex.release();

			return null;
		}

		// It doesn't take ones with quotes
		final start:String = ~/['"`$]/.match(path) ? '' : #if windows path.replace('/', '\\') #else path #end;
		final chosen:Null<String> = show(save, start);
		mutex.release();
		if (chosen == null)
			return {path: null};

		final file:String = Path.normalize(chosen);
		FileHandlers.allow(file);

		return {path: file};
	}

	/**
	 * For when it wasn't started by the game.
	 */
	public static function chooseFolder():Null<String>
	{
		final title:ConstCharStar = 'Choose the folder of a mod';
		final start:ConstCharStar = '';

		Gc.enterGCFreeZone();
		final chosen:ConstCharStar = TinyFileDialogs.selectFolderDialog(title, start);
		Gc.exitGCFreeZone();

		return untyped __cpp__('{0} == nullptr', chosen) ? null : Path.normalize(chosen.toString());
	}

	static function show(save:Bool, path:String):Null<String>
	{
		final title:ConstCharStar = save ? 'Save As' : 'Open File';
		final start:ConstCharStar = path;

		Gc.enterGCFreeZone();
		final chosen:ConstCharStar = save ? TinyFileDialogs.saveFileDialog(title, start) : TinyFileDialogs.openFileDialog(title, start);
		Gc.exitGCFreeZone();

		return untyped __cpp__('{0} == nullptr', chosen) ? null : chosen.toString();
	}
}
