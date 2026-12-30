#pragma once

#include <cstddef>

/**
 * Finds mistakes in Lua without running it.
 *
 * Each line of the result is `kind line column endLine endColumn text`, counted from 0, with columns in bytes.
 * `E` is an error. The others are globals that the file doesn't have: `C` is called, `R` read, and `W` only written.
 * It has to be freed.
 */
char *checkLua(const char *code, size_t length);
