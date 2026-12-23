package bridge;

import haxe.Exception;

/**
 * An error the client is expected to handle, told apart by its code.
 */
class BridgeError extends Exception
{
	public final code:String;

	public function new(code:String, message:String)
	{
		super(message);
		this.code = code;
	}
}
