#include "../FrameSnapshot.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>

static const char a[]="7805DB9D-22AB-4546-B734-8A8A059D20B5";
static const char b[]="440EA622-A3EE-4237-A1DB-151453078E7C";
static char path[1024];
static void paths(const char *prefix) {
    char image[1024],settings[1024],service[1024];
    snprintf(image,sizeof(image),"%s/Library/PreferenceBundles/ScreenshotToolsSettings.bundle/ScreenshotToolsSettings",prefix);
    assert(!STResolveActivePath(image,settings,sizeof(settings)));
    snprintf(image,sizeof(image),"%s/Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib",prefix);
    assert(!STResolveActivePath(image,service,sizeof(service)));
    assert(!strcmp(settings,service));
    assert(!strncmp(service,prefix,strlen(prefix)));
    assert(STResolveActivePath(image,service,1)<0);
    assert(STResolveActivePath("/Applications/Preferences.app/Preferences",settings,sizeof(settings))<0);
}
static void readPair(int fd, const STFrameHeader *h, const char *uuid, const void *png, size_t n, const void *cfg, size_t m) {
    assert(h->kind==STFrameCustom && !strcmp(h->uuid,uuid) && n==h->pngLength && m==h->cfgLength);
    void *p=malloc(n), *c=malloc(m);
    assert(!STReadFrameBytes(fd,h,p,c));
    assert(!memcmp(png,p,n) && !memcmp(cfg,c,m));
    free(p); free(c); close(fd);
}
static void *load(const char *name, size_t *n) {
    FILE *f=fopen(name,"rb"); assert(f);
    assert(!fseek(f,0,SEEK_END)); *n=(size_t)ftell(f); rewind(f);
    void *p=malloc(*n); assert(p && fread(p,1,*n,f)==*n); fclose(f); return p;
}
int main(int argc, char **argv) {
    paths("/var/jb"); paths("/private/preboot/UUID/procursus"); paths("/private/var/containers/Bundle/Application/.jbroot-12345678");
    char dir[]="/tmp/STSnapshot.XXXXXX";
    assert(mkdtemp(dir));
    snprintf(path,sizeof(path),"%s/active.stf",dir);
    STFrameHeader h,old;
    assert(STOpenFrame(path,&h)<0 && h.kind==STFrameUnknown);
    char pa[56]={1},pb[37]={2},ca[5]={3},cb[8]={4};
    assert(!STPublishFrame(path,a,pa,sizeof(pa),ca,sizeof(ca)));
    int pinned=STOpenFrame(path,&old); assert(pinned>=0);
    pid_t writer=fork(); assert(writer>=0);
    if (!writer) _exit(STPublishFrame(path,b,pb,sizeof(pb),cb,sizeof(cb))!=0);
    int status; assert(waitpid(writer,&status,0)==writer && WIFEXITED(status) && !WEXITSTATUS(status));
    readPair(pinned,&old,a,pa,sizeof(pa),ca,sizeof(ca));
    assert(STPublishFrame(path,a,pa,sizeof(pa),NULL,0)<0);
    assert(STPublishFrame(path,a,pa,ST_PNG_LIMIT+1,ca,1)<0);
    int fd=STOpenFrame(path,&h); assert(fd>=0);
    readPair(fd,&h,b,pb,sizeof(pb),cb,sizeof(cb));
    assert(!STPublishFrame(path,NULL,NULL,0,NULL,0));
    fd=STOpenFrame(path,&h); assert(fd>=0 && h.kind==STFrameBuiltin); close(fd);
    assert(!STPublishFrame(path,a,pa,sizeof(pa),ca,sizeof(ca)));
    fd=open(path,O_WRONLY); assert(fd>=0 && pwrite(fd,"X",1,sizeof(h))==1); close(fd);
    fd=STOpenFrame(path,&h); assert(fd>=0 && STReadFrameBytes(fd,&h,pa,ca)<0); close(fd);
    fd=open(path,O_WRONLY); assert(fd>=0 && pwrite(fd,"X",1,4)==1); close(fd);
    assert(STOpenFrame(path,&h)<0 && h.kind==STFrameUnknown);
    assert(!truncate(path,8)); assert(STOpenFrame(path,&h)<0 && h.kind==STFrameUnknown);
    puts("Install paths, A -> B across processes, pinned reader, failed update, explicit built-in, corrupt and missing frames OK");
    for (int i=1;i+1<argc;i+=2) {
        size_t n,m; void *p=load(argv[i],&n),*c=load(argv[i+1],&m);
        const char *uid=(i%4==1)?a:b;
        assert(!STPublishFrame(path,uid,p,n,c,m));
        fd=STOpenFrame(path,&h); assert(fd>=0);
        readPair(fd,&h,uid,p,n,c,m);
        printf("%s: PNG %zu bytes, CFG %zu bytes intact\n",argv[i],n,m);
        free(p); free(c);
    }
    assert(!unlink(path) && !rmdir(dir));
    return 0;
}
