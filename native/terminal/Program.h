#pragma once

/**
 * Programs for extensions, without a terminal. Haxe's own can't have a folder and variables of their own.
 *
 * @param command The program, then its arguments, each one ends with a 0 and the last one with two. On Windows it's a whole command line.
 * @param environment Every variable as NAME=value, separated the same way.
 * @return Its process, 0 when it could not be started.
 */
int programStart(int id, const char *command, const char *folder, const char *environment);

/**
 * Waits until there is something to read.
 *
 * @param stream 1 for the output, 2 for the errors.
 * @return How much was read, 0 at the end.
 */
int programRead(int id, int stream, char *buffer, int size);

/**
 * @param size 0 when nothing comes anymore.
 */
void programWrite(int id, const char *data, int size);

/**
 * With everything that it started.
 */
void programStop(int id);

/**
 * After everything was read.
 *
 * @return What the program ended with.
 */
int programFree(int id);
