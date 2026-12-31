package utils;

import cpp.Char;
import cpp.RawPointer;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/**
 * Copies for native code, `free` them after it.
 */
class Pointers
{
	/**
	 * Each one ends with a 0, the last one with two.
	 */
	public static function fromTexts(texts:Array<String>):RawPointer<Char>
	{
		final all:BytesBuffer = new BytesBuffer();
		for (text in texts)
		{
			all.addString(text);
			all.addByte(0);
		}
		all.addByte(0);

		return fromBytes(all.getBytes());
	}

	/**
	 * The memory of Haxe can be moved while native code waits.
	 */
	public static function fromBytes(data:Bytes):RawPointer<Char>
	{
		final copy:RawPointer<Char> = untyped __cpp__('(char *)malloc({0} + 1)', data.length);
		if (data.length > 0)
			untyped __cpp__('memcpy({0}, {1}->getBase(), {2})', copy, data.getData(), data.length);

		return copy;
	}
}
