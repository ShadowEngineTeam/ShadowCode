// Made by CMake normally. Without what we don't use: SSH, proxies, other logins and TLS, see GitHttp.cpp
#ifndef INCLUDE_features_h__
#define INCLUDE_features_h__

#define GIT_THREADS 1
#if defined(_WIN64) || defined(__LP64__)
#define GIT_ARCH_64 1
#else
#define GIT_ARCH_32 1
#endif
#define GIT_HTTPS 1
#define GIT_SHA1_COLLISIONDETECT 1
#define GIT_SHA256_BUILTIN 1
#define GIT_COMPRESSION_BUILTIN 1
#define GIT_USE_NSEC 1
#ifdef _WIN32
#define GIT_REGEX_BUILTIN 1
#define GIT_IO_WSAPOLL 1
#define GIT_QSORT_MSC
#else
#define GIT_REGEX_REGCOMP 1
#define GIT_IO_POLL 1
#define GIT_USE_FUTIMENS 1
#endif
#ifdef __APPLE__
#define GIT_USE_STAT_MTIMESPEC 1
#define GIT_QSORT_BSD
#elif !defined(_WIN32)
#define GIT_USE_STAT_MTIM 1
#endif

#endif
