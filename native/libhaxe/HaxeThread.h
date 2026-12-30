#pragma once

#include <string>

/**
 * Compiles with libhaxe and waits for it, one at a time. Gives if it worked.
 * Haxe gets its own thread, it can only be used from one and needs more stack than others have.
 */
bool runHaxe(const std::string &hxml, std::string &messages);
