#pragma once

#include <string>

/**
 * Moves a file or folder to the trash of the system.
 *
 * @param path An absolute one, as UTF-8.
 * @return What went wrong, empty when it worked.
 */
std::string moveToTrash(const char *path);
