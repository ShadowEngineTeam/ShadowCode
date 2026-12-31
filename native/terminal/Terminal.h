#pragma once

/**
 * Programs that think they run in a real terminal. Whoever starts one gives it a number, the texts are UTF-8.
 *
 * @param command The program. On Windows it is a whole command line, with quotes where they are needed.
 * @return Its process, 0 when it could not be started.
 */
int terminalStart(int id, const char *command, const char *folder, int columns, int rows);

/**
 * Waits until there is something to read.
 *
 * @return How much was read, 0 at the end.
 */
int terminalRead(int id, char *buffer, int size);

void terminalWrite(int id, const char *data, int size);

void terminalResize(int id, int columns, int rows);

/**
 * Reading ends soon after this.
 */
void terminalStop(int id);

/**
 * After the end was read.
 *
 * @return What the program ended with.
 */
int terminalFree(int id);
