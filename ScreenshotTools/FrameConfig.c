#include "FrameConfig.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <math.h>
#include <ctype.h>

bool STValidQuad(STQuad q, double w, double h) {
    if (!(w > 0 && h > 0 && w <= 16384 && h <= 16384)) return false;
    for (int i=0; i<4; i++) {
        STPixel a=q.p[i], b=q.p[(i+1)%4], c=q.p[(i+2)%4];
        if (!(a.x>=0 && a.y>=0 && a.x<=w && a.y<=h)) return false;
        if (hypot(b.x-a.x,b.y-a.y)<4 || (b.x-a.x)*(c.y-b.y)-(b.y-a.y)*(c.x-b.x)<16) return false;
    }
    return true;
}
static int field(const char *name) {
    static const char *keys[][3] = {{"tl","topleft","lt"},{"tr","topright","rt"},
        {"br","bottomright","rb"},{"bl","bottomleft","lb"},
        {"x","left",NULL},{"y","top",NULL},{"width","w",NULL},{"height","h",NULL}};
    for(int i=0;i<8;i++) for(int j=0;j<3;j++)
        if(keys[i][j] && !strcasecmp(name,keys[i][j])) return i;
    return -1;
}
static void skip(char **s) {
    while (**s && (isspace((unsigned char)**s) || strchr(",;()[]{}",**s))) (*s)++;
}
static bool number(char **s, double *value) {
    skip(s);
    char *end;
    *value=strtod(*s,&end);
    if(end==*s || !isfinite(*value) || *value<0 || *value>16384) return false;
    if (*end && !isspace((unsigned char)*end) && !strchr(",;()[]{}",*end)) return false;
    *s=end;
    return true;
}

bool STParseCFG(const char *bytes,size_t length,double w,double h,STQuad *out) {
    if (!out || !bytes || !length || length>16384 || memchr(bytes,0,length)) return false;
    char text[16385]; memcpy(text,bytes,length); text[length]=0;
    char *s=text; if (length>=3 && !memcmp(s,"\xef\xbb\xbf",3)) s+=3;
    for (char *p=s; *p; p++) if (*p=='#' || (*p=='/' && p[1]=='/')) {
        while (*p && *p!='\n' && *p!='\r') *p++=' ';
        if (!*p) break;
    }
    skip(&s);
    STQuad q={0};
    if (isalpha((unsigned char)*s)) {
        unsigned seen=0; double rect[4]={0};
        while (*s) {
            char name[20]={0}; int i=0;
            while (isalpha((unsigned char)*s) || *s=='_') {
                if(i>=19) return false;
                if (*s!='_') name[i++]=*s;
                s++;
            }
            int k=field(name);
            if(k<0 || (seen & (1U<<k))) return false;
            seen|=1U<<k;
            while (isspace((unsigned char)*s)) s++;
            if(*s!='=' && *s!=':') return false;
            s++;
            if (k<4) {
                if(!number(&s,&q.p[k].x) || !number(&s,&q.p[k].y)) return false;
            } else if (!number(&s,&rect[k-4])) return false;
            skip(&s);
        }
        if (seen==240) {
            double x=rect[0],y=rect[1],r=x+rect[2],b=y+rect[3];
            q=(STQuad){{{x,y},{r,y},{r,b},{x,b}}};
        } else if (seen!=15) return false;
    } else {
        for (int i=0;i<4;i++) if(!number(&s,&q.p[i].x) || !number(&s,&q.p[i].y)) return false;
        skip(&s); if(*s) return false;
    }
    if(!STValidQuad(q,w,h)) return false;
    *out=q;
    return true;
}

bool STWriteCFG(STQuad q,double w,double h,char *buf,size_t length) {
    if (!buf || !STValidQuad(q,w,h)) return false;
    int n=snprintf(buf,length,"tl=%.12g,%.12g\ntr=%.12g,%.12g\nbr=%.12g,%.12g\nbl=%.12g,%.12g\n",
        q.p[0].x,q.p[0].y,q.p[1].x,q.p[1].y,q.p[2].x,q.p[2].y,q.p[3].x,q.p[3].y);
    return n>0 && (size_t)n<length;
}
