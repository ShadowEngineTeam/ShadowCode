#pragma once

#include <cstddef>

/**
 * Finds mistakes in Lua without running it.
 *
 * Each line of the result is `kind line column endLine endColumn text`, counted from 0, with columns in bytes.
 * `E` is an error, and `C` a call of a global function that the file doesn't have.
 * It has to be freed.
 */
char *checkLua(const char *code, size_t length);
