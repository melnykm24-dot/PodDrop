/* Ручний config.h для збирання libgpod 0.8.3 разом із podsync (без autotools). */
#ifndef PODDROP_LIBGPOD_CONFIG_H
#define PODDROP_LIBGPOD_CONFIG_H
#define GETTEXT_PACKAGE "libgpod"
#define PACKAGE "libgpod"
#define VERSION "0.8.3"
#define HAVE_UNISTD_H 1
#define HAVE_LOCALTIME_R 1
#define HAVE_STRUCT_TM_TM_GMTOFF 1
#define HAVE_GDKPIXBUF 1
#define HAVE_G_MAPPED_FILE_UNREF 1
#define HAVE_G_INT64_HASH 1
#define HAVE_G_INT64_EQUAL 1
#define HAVE_G_CHECKSUM_RESET 1
#define LIBGPOD_BLOB_DIR "/nonexistent"
#endif
