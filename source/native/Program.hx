package native;

import cpp.Char;
import cpp.ConstCharStar;
import cpp.RawPointer;

/**
 * See native/terminal/Program.h
 */
@:buildXml('<include name="../../native/Build.xml" />')
@:include('Program.h')
extern class Program
{
	@:native('::programStart')
	static function start(id:Int, command:RawPointer<Char>, folder:ConstCharStar, environment:RawPointer<Char>):Int;

	@:native('::programRead')
	static function read(id:Int, stream:Int, buffer:RawPointer<Char>, size:Int):Int;

	@:native('::programWrite')
	static function write(id:Int, data:RawPointer<Char>, size:Int):Void;

	@:native('::programStop')
	static function stop(id:Int):Void;

	@:native('::programFree')
	static function free(id:Int):Int;
}
