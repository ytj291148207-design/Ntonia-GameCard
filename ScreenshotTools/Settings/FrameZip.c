#include "FrameZip.h"
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <limits.h>
#ifndef PATH_MAX
#define PATH_MAX 4096
#endif
#if __has_include(<archive.h>) && __has_include(<archive_entry.h>)
#include <archive.h>
#include <archive_entry.h>
#else
// The iPhoneOS SDK ships libarchive.tbd but not the C headers.
struct archive; struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_open_memory(struct archive *,const void *,size_t);
int archive_read_open_filename(struct archive *,const char *,size_t);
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

typedef struct { int index, png; char title[ST_MAX_PATH+1]; char leaf[ST_MAX_LABEL+1]; } Member;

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
static struct archive *openZipFile(const char *path) {
    if (!path || !path[0]) return NULL;
    struct stat st;
    if (lstat(path,&st) || !S_ISREG(st.st_mode) || st.st_size<22 || (uint64_t)st.st_size>ST_ZIP_FILE_LIMIT) return NULL;
    struct archive *a=archive_read_new();
    if (!a) return NULL;
    if (archive_read_support_format_zip_seekable(a)!=ARCHIVE_OK ||
        archive_read_open_filename(a,path,64*1024)!=ARCHIVE_OK) {
        archive_read_free(a); return NULL;
    }
    return a;
}
static int member(struct archive_entry *e, Member *m) {
    if (archive_entry_filetype(e)!=S_IFREG) return 0;
    const char *s=archive_entry_pathname_utf8(e);
    if (!s) s=archive_entry_pathname(e);
    if (!s || !s[0] || strlen(s)>ST_MAX_PATH) return 0;
    while (!strncmp(s,"./",2)) s+=2;
    if (*s=='/' || strchr(s,':')) return 0;
    char path[ST_MAX_PATH+1]; strcpy(path,s);
    for (char *p=path; *p; p++) {
        if (*p=='\\') *p='/';
        if ((unsigned char)*p<32) return 0;
        if ((p==path || p[-1]=='/') && (*p=='.' || *p=='/' || !strncasecmp(p,"__MACOSX/",9))) return 0;
    }
    const char *base=strrchr(path,'/'); base=base?base+1:path;
    size_t leaflen=strlen(base);
    if (leaflen>ST_MAX_LABEL) return 0;
    strcpy(m->title,path); strcpy(m->leaf,base);
    char *dot=strrchr(m->title,'.'), *leafdot=strrchr(m->leaf,'.');
    if (!dot || !leafdot) return 0;
    m->png=!strcasecmp(dot,".png");
    if (!m->png && strcasecmp(dot,".cfg")) return 0;
    *dot=0; *leafdot=0;
    return 1;
}
static int compareMembers(const void *aa,const void *bb) {
    const Member *a=aa,*b=bb;
    int order=strcasecmp(a->title,b->title);
    if (order) return order;
    return a->png==b->png?0:(a->png?-1:1);
}
static STZipResult pairMembers(Member *files, int n, STZipCatalog *out) {
    int images=0,configs=0;
    for(int i=0;i<n;i++) { if(files[i].png) images++; else configs++; }
    if (!images || !configs) return STZipNoPair;
    if (images==1 && configs==1 && strcasecmp(files[0].title,files[1].title)) {
        STZipPair *pair=&out->pairs[out->count++];
        pair->png=files[0].png?files[0].index:files[1].index;
        pair->cfg=files[0].png?files[1].index:files[0].index;
        strcpy(pair->title,files[0].png?files[0].title:files[1].title);
        return STZipOK;
    }
    qsort(files,n,sizeof *files,compareMembers);
    for(int i=0;i<n;) {
        int j=i+1;
        while(j<n && !strcasecmp(files[i].title,files[j].title)) j++;
        if (j-i==2 && files[i].png!=files[i+1].png) {
            if(out->count>=ST_MAX_SETS) return STZipLimit;
            STZipPair *pair=&out->pairs[out->count++];
            pair->png=files[i].png?files[i].index:files[i+1].index;
            pair->cfg=files[i].png?files[i+1].index:files[i].index;
            if(strlen(files[i].title)>sizeof pair->title-1) return STZipLimit;
            strcpy(pair->title,files[i].png?files[i].title:files[i+1].title);
        }
        i=j;
    }
    return out->count?STZipOK:STZipAmbiguous;
}
static STZipResult scanArchive(struct archive *a, STZipCatalog *out) {
    Member *files=calloc(ST_MAX_FILES,sizeof *files);
    STZipResult r=STZipInvalid;
    int n=0;
    if (files) for (int i=0;;i++) {
        struct archive_entry *e=NULL;
        int status=archive_read_next_header(a,&e);
        if (status==ARCHIVE_EOF) { r=pairMembers(files,n,out); break; }
        if ((status!=ARCHIVE_OK && status!=ARCHIVE_WARN) || !e) break;
        if (i>=ST_MAX_ARCHIVE_ENTRIES) { r=STZipLimit; break; }
        Member candidate={0};
        if (member(e,&candidate)) {
            if (n>=ST_MAX_FILES) { r=STZipLimit; break; }
            candidate.index=i; files[n++]=candidate;
        }
    }
    free(files);
    return r;
}
STZipResult STZipList(const void *data, size_t len, STZipCatalog *out) {
    if (!out) return STZipInvalid;
    out->count=0;
    if (len>ST_ZIP_LIMIT) return STZipLimit;
    struct archive *a=openZip(data,len);
    if (!a) return STZipInvalid;
    STZipResult r=scanArchive(a,out);
    archive_read_free(a);
    return r;
}
STZipResult STZipListFile(const char *path, STZipCatalog *out) {
    if (!out) return STZipInvalid;
    out->count=0;
    struct archive *a=openZipFile(path);
    if (!a) {
        struct stat st;
        return path && !lstat(path,&st) && (uint64_t)st.st_size>ST_ZIP_FILE_LIMIT ? STZipLimit : STZipInvalid;
    }
    STZipResult r=scanArchive(a,out);
    archive_read_free(a);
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
static STZipResult extractArchive(struct archive *a, STZipPair pair, STZipContent *out) {
    STZipResult result=STZipInvalid;
    for (uint32_t i=0;i<ST_MAX_ARCHIVE_ENTRIES;i++) {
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
    return result;
}
STZipResult STZipExtract(const void *data, size_t len, STZipPair pair, STZipContent *out) {
    if (!out) return STZipInvalid;
    *out=(STZipContent){0};
    struct archive *a=openZip(data,len);
    if (!a) return STZipInvalid;
    STZipResult result=extractArchive(a,pair,out);
    archive_read_free(a);
    if (result!=STZipOK) { free(out->png); free(out->cfg); *out=(STZipContent){0}; }
    return result;
}
STZipResult STZipExtractFile(const char *path, STZipPair pair, STZipContent *out) {
    if (!out) return STZipInvalid;
    *out=(STZipContent){0};
    struct archive *a=openZipFile(path);
    if (!a) return STZipInvalid;
    STZipResult result=extractArchive(a,pair,out);
    archive_read_free(a);
    if (result!=STZipOK) { free(out->png); free(out->cfg); *out=(STZipContent){0}; }
    return result;
}
