#pragma once

/**
 * Runs it on a thread with a lot of stack, and waits for that. Phones give others less than 1 MB.
 *
 * @return False when there was no thread for it.
 */
bool runWithBigStack(void (*job)(void *), void *data);
