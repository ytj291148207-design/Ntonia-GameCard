#pragma once
#include <stddef.h>
#include <stdint.h>

#define ST_ZIP_LIMIT (96u*1024u*1024u) /* in-memory/test API only */
#define ST_ZIP_FILE_LIMIT (8ULL*1024u*1024u*1024u)
#define ST_IMAGE_LIMIT (24u*1024u*1024u)
#define ST_CFG_LIMIT 16384u
#define ST_MAX_FILES 8192 /* eligible .png/.cfg members held in the index */
#define ST_MAX_ARCHIVE_ENTRIES 65536
#define ST_MAX_SETS 4096
#define ST_MAX_PATH 1024
#define ST_MAX_LABEL 257

typedef enum { STZipOK, STZipInvalid, STZipLimit, STZipNoPair, STZipLocked, STZipAmbiguous } STZipResult;
typedef struct { uint32_t png, cfg; char title[ST_MAX_PATH+1]; } STZipPair;
typedef struct { size_t count; STZipPair pairs[ST_MAX_SETS]; } STZipCatalog;
typedef struct { void *png, *cfg; size_t pngLength, cfgLength; } STZipContent;

// No archive name is ever used as a filesystem path. Read only a selected pair.
STZipResult STZipList(const void *data, size_t len, STZipCatalog *catalog);
// On success, caller owns the two malloc-backed buffers.
STZipResult STZipExtract(const void *data, size_t len, STZipPair pair, STZipContent *out);
// File-based variants scan large archives without copying the whole ZIP into RAM.
STZipResult STZipListFile(const char *path, STZipCatalog *catalog);
STZipResult STZipExtractFile(const char *path, STZipPair pair, STZipContent *out);
