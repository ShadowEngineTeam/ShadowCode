package native;

import cpp.ConstCharStar;

/**
 * Alerts and file dialogs.
 * https://sourceforge.net/projects/tinyfiledialogs
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('tinyfiledialogs.h')
extern class TinyFileDialogs
{
	/**
	 * Quotes aren't allowed in the texts.
	 *
	 * @param type `ok`, `okcancel`, `yesno` or `yesnocancel`
	 * @param icon `info`, `warning`, `error` or `question`
	 * @return 1 for ok and yes, 0 for cancel and no
	 */
	@:native('tinyfd_messageBox')
	static function messageBox(title:ConstCharStar, message:ConstCharStar, type:ConstCharStar, icon:ConstCharStar, defaultButton:Int):Int;

	/**
	 * @return Null when nothing was chosen.
	 */
	@:native('tinyfd_saveFileDialog')
	static function saveFileDialog(title:ConstCharStar, path:ConstCharStar, filterCount:Int = 0, ?filters:cpp.RawConstPointer<ConstCharStar>, ?description:ConstCharStar):ConstCharStar;

	@:native('tinyfd_openFileDialog')
	static function openFileDialog(title:ConstCharStar, path:ConstCharStar, filterCount:Int = 0, ?filters:cpp.RawConstPointer<ConstCharStar>, ?description:ConstCharStar, canSelectMany:Int = 0):ConstCharStar;

	@:native('tinyfd_selectFolderDialog')
	static function selectFolderDialog(title:ConstCharStar, path:ConstCharStar):ConstCharStar;
}
