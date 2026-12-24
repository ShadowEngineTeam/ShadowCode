package native;

import cpp.ConstCharStar;
import cpp.SizeT;

/**
 * The parts of C++'s own file functions that Haxe doesn't have.
 */
@:include('filesystem')
extern class StdFilesystem
{
	@:native('std::filesystem::u8path')
	static function path(path:ConstCharStar):StdPath;

	/**
	 * Deletes a file, an empty folder, or a link without touching what it points to.
	 */
	@:native('std::filesystem::remove')
	static function remove(path:StdPath, error:StdErrorCode):Bool;

	/**
	 * Same, with everything inside of the folder.
	 */
	@:native('std::filesystem::remove_all')
	static function removeAll(path:StdPath, error:StdErrorCode):SizeT;

	/**
	 * Replaces the file that is already there, unlike Haxe's own on Windows.
	 */
	@:native('std::filesystem::rename')
	static function rename(path:StdPath, newPath:StdPath, error:StdErrorCode):Void;

	/**
	 * In milliseconds, but counted from a different year on every system.
	 */
	extern static inline function getModifiedTime(path:StdPath, error:StdErrorCode):Float
	{
		return
			untyped __cpp__('(double)std::chrono::duration_cast<std::chrono::milliseconds>(std::filesystem::last_write_time({0}, {1}).time_since_epoch()).count()',
				path,
			error);
	}
}

@:include('filesystem')
@:native('std::filesystem::path')
@:structAccess
extern class StdPath
{
}

@:include('system_error')
@:native('std::error_code')
@:structAccess
extern class StdErrorCode
{
	@:native('std::error_code')
	static function create():StdErrorCode;

	function value():Int;
}
