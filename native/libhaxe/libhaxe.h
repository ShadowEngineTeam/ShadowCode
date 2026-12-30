#ifndef LIBHAXE_H
#define LIBHAXE_H

/*
 * The Haxe compiler as a library. All of it has to be called from the same thread.
 *
 * The standard library is found like the haxe program does, set HAXE_STD_PATH if it isn't next to the program.
 * That folder has to be called "std".
 *
 * Also needs these when linking:
 *   Linux:   -lm -ldl -lpthread
 *   Android: -lm -ldl
 *   Apple:   -framework CoreFoundation -framework CoreServices -framework Security
 *   Web:     -pthread -fwasm-exceptions, and at least -sSTACK_SIZE=5MB
 *   Windows: -lws2_32 -lcrypt32 -lbcrypt -liphlpapi -luserenv -lpsapi -ldbghelp -lole32 -lshell32 -lversion
 */

#ifdef __cplusplus
extern "C" {
#endif

/* Call it once, before the others. */
void haxe_init(void);

/*
 * Compiles with the arguments of a .hxml file, gives 1 if it worked. *messages has the errors and warnings.
 *
 * Editors can ask with "--display", the unsaved file goes after a \1 at the end.
 *
 * Files are kept in memory to make the next builds faster. Projects with the same module names
 * are mixed up unless each has its own define, like "-D project=name".
 */
int haxe_compile(const char *hxml, char **messages);

/* Frees the messages. */
void haxe_free(char *messages);

#ifdef __cplusplus
}
#endif

#endif
