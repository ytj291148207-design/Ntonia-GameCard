#include "../PreviewGeometry.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    STSquare p=STCenterSquare(18,615,88,190);
    assert(p.side==88 && p.x==18 && p.y==666);
    STSquare l=STCenterSquare(18,245,190,88);
    assert(l.side==88 && l.y==245 && l.x==69);
    assert(STCenterSquare(-22,0,90,90).x==-22);
    assert(STCenterSquare(0,0,0,14).side==0);
    assert(STCenterSquare(NAN,0,40,14).side==0);
    assert(STMiniatureFootprint(88,190,390,844));
    assert(STMiniatureFootprint(190,88,844,390));
    assert(!STMiniatureFootprint(390,844,390,844));
    assert(!STMiniatureFootprint(330,640,390,844));
    assert(!STMiniatureFootprint(700,500,1024,768));
    assert(!STMiniatureFootprint(390,1,390,844));
    assert(!STMiniatureFootprint(0,0,0,0));
    puts("Square preview: portrait, landscape, square, invalid geometry and fullscreen guards OK");
}
