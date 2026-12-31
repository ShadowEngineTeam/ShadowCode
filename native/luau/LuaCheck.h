#pragma once

#include <cstddef>

/**
 * Finds mistakes in Lua without running it.
 *
 * Each line of the result is `kind line column endLine endColumn text`, counted from 0, with columns in bytes.
 * `E` is an error. The others are globals that the file doesn't have: `C` is called, `R` read, and `W` only written.
 * `T` is a text right after something that isn't a function in this file, with its name if it's a global.
 * `H` is the text with HScript that runHaxeCode gets, and the names it brings with it.
 * `A` is a call of a global function, with a letter for each argument (see getKind). After it come its texts as `P` and the names
 * in its tables as `K`, both start with the number of the argument.
 * `D` is a name that a field gets somewhere in the file. `I` is a field that is used: what has it, `.` or `:`, and its name. What has it is
 * `G` and the name of a global, `T` and the name of a table that is only from this file, `S` for a text, or something else.
 * It has to be freed.
 */
char *checkLua(const char *code, size_t length);
