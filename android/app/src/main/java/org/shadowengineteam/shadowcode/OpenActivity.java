package org.shadowengineteam.shadowcode;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/**
 * Starts the editor for Shadow Engine. The game opens us like a website, and Android would close the editor whenever it's left then.
 */
public class OpenActivity extends Activity
{
	@Override
	protected void onCreate(Bundle state)
	{
		super.onCreate(state);
		startActivity(new Intent(this, MainActivity.class).setData(getIntent().getData()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
		finish();
	}
}
