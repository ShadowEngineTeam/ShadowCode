package org.shadowengineteam.shadowcode;

import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputConnectionWrapper;

/**
 * Keyboards keep the word that's being typed to themselves and send all of it again for each letter, which the editor doesn't show right.
 * This only passes on what changed, so the editor gets plain letters.
 *
 * Asking for a password field does that too, but then keyboards turn things off and can block screenshots.
 */
class CodeInputConnection extends InputConnectionWrapper
{
	/**
	 * What the keyboard thinks it can still change: the part of the word before the cursor and the one after it.
	 */
	private String before = "";
	private String after = "";

	CodeInputConnection(InputConnection target)
	{
		super(target, false);
	}

	@Override
	public boolean setComposingText(CharSequence text, int cursor)
	{
		String word = text.toString();
		replaceWord(word);
		before = word.endsWith(after) ? word.substring(0, word.length() - after.length()) : word;

		return true;
	}

	@Override
	public boolean commitText(CharSequence text, int cursor)
	{
		replaceWord(text.toString());
		forgetWord();

		return true;
	}

	@Override
	public boolean setComposingRegion(int start, int end)
	{
		forgetWord();
		CharSequence selected = getSelectedText(0);
		if (start == end || (selected != null && selected.length() > 0))
			return true;

		// The positions are from the start of the text field, which the keyboard only knows the same way
		int first = Math.min(start, end);
		int length = Math.abs(end - start);
		CharSequence left = getTextBeforeCursor(Integer.MAX_VALUE / 2, 0);
		if (left == null || first > left.length() || first + length < left.length())
			return true;

		before = left.subSequence(first, left.length()).toString();
		CharSequence right = getTextAfterCursor(length - before.length(), 0);
		after = right == null ? "" : right.toString();

		return true;
	}

	@Override
	public boolean finishComposingText()
	{
		forgetWord();

		return super.finishComposingText();
	}

	@Override
	public boolean deleteSurroundingText(int left, int right)
	{
		forgetWord();

		return super.deleteSurroundingText(left, right);
	}

	@Override
	public boolean setSelection(int start, int end)
	{
		forgetWord();

		return super.setSelection(start, end);
	}

	private void forgetWord()
	{
		before = "";
		after = "";
	}

	/**
	 * The cursor could be somewhere else by now, without the keyboard knowing.
	 */
	private void checkWord()
	{
		if (before.isEmpty() && after.isEmpty())
			return;

		CharSequence left = getTextBeforeCursor(before.length(), 0);
		// The text field of the editor can have less than the whole word
		if (left == null || !(before.endsWith(left.toString()) || left.toString().endsWith(before)))
			forgetWord();
	}

	private void replaceWord(String word)
	{
		checkWord();
		if (!word.endsWith(after))
		{
			super.deleteSurroundingText(0, after.length());
			after = "";
		}
		String text = word.substring(0, word.length() - after.length());

		int same = 0;
		while (same < before.length() && same < text.length() && before.charAt(same) == text.charAt(same))
			same++;

		super.beginBatchEdit();
		if (same < before.length())
			super.deleteSurroundingText(before.length() - same, 0);
		if (same < text.length())
			super.commitText(text.substring(same), 1);
		super.endBatchEdit();
	}
}
