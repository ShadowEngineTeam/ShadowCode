package;

class PlayState extends states.PlayState
{
    public function new() 
    {
        trace('wooo');
        super();
    }

    override public function beatHit():Void
    {
        super.beatHit();
        trace('hit a beat: $curBeat');
    }

    override public function stepHit():Void
    {
        super.stepHit();
        trace('hit a step: $curStep');
    }
}