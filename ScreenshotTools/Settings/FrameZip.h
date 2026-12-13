#pragma once
#include <stddef.h>
#include <stdint.h>

#define ST_ZIP_LIMIT (96u*1024u*1024u)
#define ST_IMAGE_LIMIT (24u*1024u*1024u)
#define ST_CFG_LIMIT 16384u
#define ST_MAX_FILES 256
#define ST_MAX_SETS 64

typedef enum { STZipOK, STZipInvalid, STZipLimit, STZipNoPair, STZipLocked, STZipAmbiguous } STZipResult;
typedef struct { int png, cfg; char title[1025]; } STZipPair;
typedef struct { size_t count; STZipPair pairs[ST_MAX_SETS]; } STZipCatalog;
typedef struct { void *png, *cfg; size_t pngLength, cfgLength; } STZipContent;

// No archive name is ever used as a filesystem path. Read only a selected pair.
STZipResult STZipList(const void *data, size_t len, STZipCatalog *catalog);
// On success, caller owns the two malloc-backed buffers.
STZipResult STZipExtract(const void *data, size_t len, STZipPair pair, STZipContent *out);
