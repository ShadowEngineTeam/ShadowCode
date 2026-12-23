package native;

import cpp.ConstCharStar;

/**
 * Moves files and folders to the system's trash.
 * https://github.com/robertguetzkow/libtrashcan
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('trashcan.h')
extern class Trashcan
{
	/**
	 * @return 0 when it worked
	 */
	@:native('trashcan_soft_delete')
	static function softDelete(path:ConstCharStar):Int;

	@:native('trashcan_status_msg')
	static function statusMessage(status:Int):ConstCharStar;
}
