package native;

import cpp.Char;
import cpp.ConstCharStar;
import cpp.RawPointer;

/**
 * See native/terminal/Terminal.h
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('Terminal.h')
extern class Terminal
{
	@:native('::terminalStart')
	static function start(id:Int, command:ConstCharStar, folder:ConstCharStar, columns:Int, rows:Int):Int;

	@:native('::terminalRead')
	static function read(id:Int, buffer:RawPointer<Char>, size:Int):Int;

	@:native('::terminalWrite')
	static function write(id:Int, data:RawPointer<Char>, size:Int):Void;

	@:native('::terminalResize')
	static function resize(id:Int, columns:Int, rows:Int):Void;

	@:native('::terminalStop')
	static function stop(id:Int):Void;

	@:native('::terminalFree')
	static function free(id:Int):Int;
}
