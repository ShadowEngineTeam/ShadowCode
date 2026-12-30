#pragma once

#include <cstddef>

/**
 * Finds mistakes in Lua without running it.
 *
 * Each line of the result is `kind line column endLine endColumn text`, counted from 0, with columns in bytes.
 * `E` is an error. The others are globals that the file doesn't have: `C` is called, `R` read, and `W` only written.
 * `T` is a text right after something that isn't a function in this file, with its name if it's a global.
 * `H` is the text with HScript that runHaxeCode gets, and the names it brings with it.
 * It has to be freed.
 */
char *checkLua(const char *code, size_t length);
