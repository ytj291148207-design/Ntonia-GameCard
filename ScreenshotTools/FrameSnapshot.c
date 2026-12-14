#include "FrameSnapshot.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

_Static_assert(sizeof(STFrameHeader)==64,"STF1 format");
static int fail(int code) { errno=code; return -1; }

int STResolveActivePath(const char *image, char *output, size_t size) {
    // Derive the actual install prefix from *this* image, not Preferences.app
    // or ScreenshotServicesService.app. The prefix can change across reboots.
    static const char *suffixes[]={
        "/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib",
        "/usr/lib/TweakInject/ScreenshotTools.dylib",
        "/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings"
    };
    if (!image || image[0]!='/' || !output || !size) return fail(EINVAL);
    size_t len=strlen(image);
    for (size_t i=0;i<sizeof(suffixes)/sizeof(*suffixes);i++) {
        size_t n=strlen(suffixes[i]);
        if (len>=n && !strcmp(image+len-n,suffixes[i])) {
            int count=snprintf(output,size,"%.*s/Library/" ST_ACTIVE_DIR "/" ST_ACTIVE_FILE,(int)(len-n),image);
            return count>0 && (size_t)count<size?0:fail(ENAMETOOLONG);
        }
    }
    return fail(EINVAL);
}

static int validID(const char *s) {
    if (!s || strnlen(s,37)!=36) return 0;
    for (int i=0;i<36;i++) {
        if (i==8 || i==13 || i==18 || i==23) { if (s[i]!='-') return 0; }
        else if (!strchr("0123456789ABCDEFabcdef",s[i])) return 0;
    }
    return 1;
}
static int valid(const STFrameHeader *h) {
    if (memcmp(h->magic,"STF1",4) || h->headerCRC!=crc32(0,(const Bytef *)h,offsetof(STFrameHeader,headerCRC))) return 0;
    if (h->kind==STFrameBuiltin) return !h->uuid[0] && !h->pngLength && !h->cfgLength && !h->payloadCRC;
    return h->kind==STFrameCustom && validID(h->uuid) && h->pngLength>=24 && h->pngLength<=ST_PNG_LIMIT &&
           h->cfgLength && h->cfgLength<=ST_ACTIVE_CFG_MAX;
}
static int transfer(int fd, void *buffer, size_t count, int writing) {
    unsigned char *p=buffer;
    while (count) {
        ssize_t n=writing?write(fd,p,count):read(fd,p,count);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) return n<0?-1:fail(EIO);
        p+=n; count-=(size_t)n;
    }
    return 0;
}
static uint32_t checksum(const STFrameHeader *h, const void *png, const void *cfg) {
    return (uint32_t)crc32(crc32(0,png,h->pngLength),cfg,h->cfgLength);
}
int STPublishFrame(const char *path, const char *uuid, const void *png, size_t pngLength,
                   const void *cfg, size_t cfgLength) {
    if (!path || pngLength>ST_PNG_LIMIT || cfgLength>ST_ACTIVE_CFG_MAX) return fail(EINVAL);
    STFrameHeader h={.magic="STF1",.kind=uuid?STFrameCustom:STFrameBuiltin,
                     .pngLength=(uint32_t)pngLength,.cfgLength=(uint32_t)cfgLength};
    if (uuid) {
        if (!validID(uuid) || !png || !cfg || !pngLength || !cfgLength) return fail(EINVAL);
        memcpy(h.uuid,uuid,sizeof(h.uuid));
        h.payloadCRC=checksum(&h,png,cfg);
    }
    h.headerCRC=(uint32_t)crc32(0,(const Bytef *)&h,offsetof(STFrameHeader,headerCRC));
    if (!valid(&h)) return fail(EINVAL);
    char tmp[PATH_MAX];
    int len=snprintf(tmp,sizeof(tmp),"%s.XXXXXX",path);
    if (len<0 || (size_t)len>=sizeof(tmp)) return fail(ENAMETOOLONG);
    int fd=mkstemp(tmp);
    if (fd<0) return -1;
    int result=transfer(fd,&h,sizeof(h),1) || transfer(fd,(void *)png,pngLength,1) ||
               transfer(fd,(void *)cfg,cfgLength,1) || fsync(fd);
    int err=result?errno:0;
    if (close(fd)<0 && !err) err=errno;
    if (!err && rename(tmp,path)<0) err=errno;
    if (err) { unlink(tmp); return fail(err); }
    return 0;
}
int STOpenFrame(const char *path, STFrameHeader *header) {
    if (!header) return fail(EINVAL);
    memset(header,0,sizeof(*header));
    if (!path) return fail(EINVAL);
    int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if (fd<0) return -1;
    struct stat st;
    STFrameHeader h;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode) || transfer(fd,&h,sizeof(h),0) || !valid(&h) ||
        st.st_size!=(off_t)(sizeof(h)+h.pngLength+h.cfgLength)) {
        close(fd); return fail(EBADMSG);
    }
    *header=h;
    return fd;
}
int STReadFrameBytes(int fd, const STFrameHeader *h, void *png, void *cfg) {
    if (!h || !valid(h) || h->kind!=STFrameCustom || !png || !cfg) return fail(EINVAL);
    if (transfer(fd,png,h->pngLength,0) || transfer(fd,cfg,h->cfgLength,0)) return -1;
    return checksum(h,png,cfg)==h->payloadCRC?0:fail(EBADMSG);
}
