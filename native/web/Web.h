#pragma once

#include <string>

struct WebRequest
{
	int client;
	bool isText;
	std::string data;
};

/**
 * Makes the folder that's kept between visits, the same one as the game's. Has to be called off the page's thread.
 */
void webMountStorage();

/**
 * Waits for the next request of the page.
 */
WebRequest webRead();

/**
 * @param client Which one asked, or 0 for all of them.
 */
void webSend(int client, bool isText, const char *data, int length);

/**
 * For what happens before the editor is there.
 */
void webTell(const char *type, const char *text);
