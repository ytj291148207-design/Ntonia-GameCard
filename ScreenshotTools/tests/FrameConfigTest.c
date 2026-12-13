#include "../FrameConfig.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>

static bool parse(const char *s, STQuad *q) { return STParseCFG(s,strlen(s),1080,2100,q); }
int main(int argc, char **argv) {
    char buf[256]; STQuad q;
    if (argc>1) {
        FILE *f=fopen(argv[1],"rb"); assert(f);
        size_t length=fread(buf,1,sizeof buf,f); fclose(f);
        assert(STParseCFG(buf,length,1080,2100,&q));
        assert(q.p[0].x==100 && q.p[2].y==2002);
        char result[256]; assert(STWriteCFG(q,1080,2100,result,sizeof result));
        assert(strlen(result)==length && !memcmp(buf,result,length));
    }
    const char *ok[]={"tl=100,98\ntr=980,98\nbr=980,2002\nbl=100,2002\n",
        "# test\r\nx=100\ny=98\nwidth=880\nheight=1904\n", "100,98;980,98;980,2002;100,2002",
        "\xef\xbb\xbfTopLeft:(100,98)\r\nBL=100,2002\nTopRight=980,98// test\nBR=980,2002"};
    for(size_t i=0;i<sizeof(ok)/sizeof(ok[0]);i++) {
        assert(parse(ok[i],&q)); assert(STWriteCFG(q,1080,2100,buf,sizeof buf)); assert(!strcmp(buf,ok[0]));
    }
    assert(parse("20.5,82 800,103.4 990,1701 55,1620",&q));
    assert(!STWriteCFG(q,1080,2100,buf,2));
    assert(STWriteCFG(q,1080,2100,buf,sizeof buf)); assert(parse(buf,&q));
    assert(q.p[1].y==103.4);
    const char *bad[]={"", "1 2 3 4", "0 0 100 100 0 100 100 0", "0 0 0 100 100 100 100 0",
        "0 0 100 0 100 0 0 80", "0 0 1081 0 100 100 0 80", "x=-1 y=1 w=100 h=100", "x=nan y=1 w=10 h=100",
        "x=0 x=20 y=0 w=100 h=100", "x=0 y=0 width=100 height=100 extra=1", "0,0 1,0 1,1 0,1"};
    for(size_t i=0;i<sizeof(bad)/sizeof(bad[0]);i++) assert(!parse(bad[i],&q));
    assert(!STParseCFG("a\0b",3,1080,2100,&q));
    assert(!STParseCFG("a",16385,1080,2100,&q));
    puts("CFG round-trip, skew, rectangle and rejection tests passed");
    return 0;
}
