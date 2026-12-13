#include "FrameZip.h"
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#if __has_include(<archive.h>) && __has_include(<archive_entry.h>)
#include <archive.h>
#include <archive_entry.h>
#else
// The iPhoneOS SDK ships libarchive.tbd but not the C headers.
struct archive; struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_open_memory(struct archive *,const void *,size_t);
int archive_read_next_header(struct archive *,struct archive_entry **);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
ssize_t archive_read_data(struct archive *,void *,size_t);
int archive_read_free(struct archive *);
#define ARCHIVE_OK 0
#define ARCHIVE_EOF 1
#define ARCHIVE_WARN (-20)
#endif

typedef struct { int index, png; char stem[1025]; } Member;

static struct archive *openZip(const void *data, size_t len) {
    if (!data || len<22 || len>ST_ZIP_LIMIT) return NULL;
    struct archive *a=archive_read_new();
    if (!a) return NULL;
    if (archive_read_support_format_zip_seekable(a)!=ARCHIVE_OK ||
        archive_read_open_memory(a,data,len)!=ARCHIVE_OK) {
        archive_read_free(a); return NULL;
    }
    return a;
}
static int member(struct archive_entry *e, Member *m) {
    if (archive_entry_filetype(e)!=S_IFREG) return 0;
    const char *s=archive_entry_pathname_utf8(e);
    if (!s) s=archive_entry_pathname(e);
    if (!s || !s[0] || strlen(s)>=sizeof m->stem) return 0;
    while (!strncmp(s,"./",2)) s+=2;
    if (*s=='/' || strchr(s,':')) return 0;
    strcpy(m->stem,s);
    for (char *p=m->stem; *p; p++) {
        if (*p=='\\') *p='/';
        if ((unsigned char)*p<32) return 0;
        if ((p==m->stem || p[-1]=='/') && (*p=='.' || *p=='/' || !strncasecmp(p,"__MACOSX/",9))) return 0;
    }
    char *dot=strrchr(m->stem,'.');
    if (!dot) return 0;
    m->png=!strcasecmp(dot,".png");
    if (!m->png && strcasecmp(dot,".cfg")) return 0;
    *dot=0;
    return 1;
}
static const char *leaf(const char *s) {
    const char *slash=strrchr(s,'/');
    return slash?slash+1:s;
}
static int matches(const Member *members,int n,const Member *m,int basename,int *result) {
    int count=0;
    for(int i=0;i<n;i++) {
        if (m->png==members[i].png) continue;
        if (basename ? strcasecmp(leaf(m->stem),leaf(members[i].stem)) : strcasecmp(m->stem,members[i].stem)) continue;
        *result=i; count++;
    }
    return count;
}
static STZipResult pairMembers(Member *files, int n, STZipCatalog *out) {
    int images=0,configs=0,last=-1;
    for(int i=0;i<n;i++) {
        if(files[i].png) images++;
        else { configs++; last=i; }
    }
    if (!images || !configs) return STZipNoPair;
    for(int i=0;i<n;i++) {
        if (!files[i].png) continue;
        int cfg=-1,back=-1;
        if (images==1 && configs==1) cfg=last;
        else {
            int leafOnly=!matches(files,n,&files[i],0,&cfg);
            if (matches(files,n,&files[i],leafOnly,&cfg)!=1 ||
                matches(files,n,&files[cfg],leafOnly,&back)!=1 || back!=i) continue;
        }
        if (out->count>=ST_MAX_SETS) return STZipLimit;
        STZipPair *p=&out->pairs[out->count++];
        p->png=files[i].index; p->cfg=files[cfg].index;
        strcpy(p->title,files[i].stem);
    }
    return out->count?STZipOK:STZipAmbiguous;
}
STZipResult STZipList(const void *data, size_t len, STZipCatalog *out) {
    if (!out) return STZipInvalid;
    out->count=0;
    if (len>ST_ZIP_LIMIT) return STZipLimit;
    struct archive *a=openZip(data,len);
    if (!a) return STZipInvalid;
    Member *files=calloc(ST_MAX_FILES,sizeof *files);
    STZipResult r=STZipInvalid;
    int n=0;
    if (files) for (int i=0;;i++) {
        struct archive_entry *e=NULL;
        int status=archive_read_next_header(a,&e);
        if (status==ARCHIVE_EOF) { r=pairMembers(files,n,out); break; }
        if ((status!=ARCHIVE_OK && status!=ARCHIVE_WARN) || !e) break;
        if (i>=ST_MAX_FILES) { r=STZipLimit; break; }
        if (member(e,&files[n])) { files[n].index=i; n++; }
    }
    free(files); archive_read_free(a);
    return r;
}

static STZipResult readItem(struct archive *a, struct archive_entry *e, size_t limit,
                            void **data, size_t *length) {
    if (archive_entry_is_encrypted(e)) return STZipLocked;
    int64_t bytes=archive_entry_size(e);
    if (bytes<=0) return STZipInvalid;
    if ((uint64_t)bytes>limit) return STZipLimit;
    size_t n=(size_t)bytes;
    unsigned char *buf=malloc(n);
    if (!buf) return STZipLimit;
    for (size_t pos=0;pos<n;) {
        ssize_t got=archive_read_data(a,buf+pos,n-pos);
        if (got<=0) { free(buf); return STZipInvalid; }
        pos+=(size_t)got;
    }
    // Consume the end of the entry (including libarchive's CRC check).
    unsigned char end;
    if (archive_read_data(a,&end,1)!=0) { free(buf); return STZipInvalid; }
    *data=buf; *length=n;
    return STZipOK;
}
STZipResult STZipExtract(const void *data, size_t len, STZipPair pair, STZipContent *out) {
    if (!out) return STZipInvalid;
    *out=(STZipContent){0};
    struct archive *a=openZip(data,len);
    if (!a) return STZipInvalid;
    STZipResult result=STZipInvalid;
    for (int i=0;i<ST_MAX_FILES;i++) {
        struct archive_entry *e=NULL;
        int status=archive_read_next_header(a,&e);
        if ((status!=ARCHIVE_OK && status!=ARCHIVE_WARN) || !e) break;
        if (i!=pair.png && i!=pair.cfg) continue;
        Member m={0};
        if (!member(e,&m) || m.png!=(i==pair.png)) break;
        STZipResult r=m.png ? readItem(a,e,ST_IMAGE_LIMIT,&out->png,&out->pngLength)
                             : readItem(a,e,ST_CFG_LIMIT,&out->cfg,&out->cfgLength);
        if (r!=STZipOK) { result=r; break; }
        if (out->cfg && out->png) { result=STZipOK; break; }
    }
    archive_read_free(a);
    if (result!=STZipOK) {
        free(out->png); free(out->cfg); *out=(STZipContent){0};
    }
    return result;
}
