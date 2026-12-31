package project;

typedef ProgramStart =
{
	var id:Int;
	var program:String;
	var args:Array<String>;
	var folder:String;
	/**
	 * NAME=value
	 */
	var environment:Array<String>;
	/**
	 * Whether `program` is a line for the shell.
	 */
	var isShell:Bool;
}
