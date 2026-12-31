package native;

import cpp.ConstCharStar;
import cpp.StdString;

/**
 * See native/trash/Trash.h
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('Trash.h')
extern class Trash
{
	/**
	 * @return What went wrong, empty when it worked.
	 */
	@:native('::moveToTrash')
	static function move(path:ConstCharStar):StdString;
}
