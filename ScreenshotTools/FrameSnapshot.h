#pragma once
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// One file per installation, never an app container or a cached defaults domain.
#define ST_ACTIVE_DIR "Application Support/ScreenshotTools"
#define ST_ACTIVE_FILE "active.stf"
#define ST_PNG_LIMIT (24u * 1024u * 1024u)
#define ST_ACTIVE_CFG_MAX 16384u

typedef enum { STFrameUnknown=0, STFrameBuiltin=1, STFrameCustom=2 } STFrameKind;
// Both supported ABIs are little-endian. Zero all reserved and unused bytes.
typedef struct {
    char magic[4];
    uint32_t kind, pngLength, cfgLength, payloadCRC;
    char uuid[37];
    unsigned char reserved[3];
    uint32_t headerCRC;
} STFrameHeader;

int STResolveActivePath(const char *image, char *output, size_t size);
// Passing NULL for uuid explicitly selects the built-in shell. Errors never
// imply a selection. Readers keep the same descriptor until rendering starts.
int STPublishFrame(const char *path, const char *uuid, const void *png, size_t pngLength,
                   const void *cfg, size_t cfgLength);
int STOpenFrame(const char *path, STFrameHeader *header);
int STReadFrameBytes(int fd, const STFrameHeader *header, void *png, void *cfg);
#ifdef __cplusplus
}
#endif
