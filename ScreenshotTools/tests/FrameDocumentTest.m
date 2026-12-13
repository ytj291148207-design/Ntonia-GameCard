#import "../FrameDocument.h"
#include <assert.h>

static NSData *json(NSDictionary *d) {
    return [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
}
int main(void) {
    @autoreleasepool {
        NSMutableDictionary *doc=[@{@"name":@"Test",@"author":@"Example",@"mode":@"single",
            @"left_top_x":@40,@"left_top_y":@120,@"right_top_x":@912,@"right_top_y":@100,
            @"left_bottom_x":@85,@"left_bottom_y":@1810,@"right_bottom_x":@954,@"right_bottom_y":@1799,
            @"template_width":@1000,@"template_height":@2000} mutableCopy];
        STQuad q={0}; NSDictionary *meta=nil; NSString *reason=nil;
        assert(STDecodeConfig(json(doc),1000,2000,&q,&meta,&reason));
        assert(q.p[0].x==40 && q.p[1].x==912 && q.p[2].x==954 && q.p[3].x==85);
        assert(q.p[0].y==120 && q.p[1].y==100 && q.p[2].y==1799 && q.p[3].y==1810);
        NSData *copy=STEncodeSingle(q,1000,2000,meta[@"name"],meta[@"author"]);
        assert([[NSJSONSerialization JSONObjectWithData:copy options:0 error:nil] isEqual:doc]);
        assert(STDecodeConfig(copy,500,1000,&q,NULL,NULL));
        assert(q.p[3].x==42.5 && q.p[2].y==899.5);
        assert(!STDecodeConfig(copy,800,800,&q,NULL,&reason) && reason.length);
        doc[@"left_top_y"]=@"120";
        assert(STDecodeConfig(json(doc),1000,2000,&q,NULL,NULL));
        for(id bad in @[@NO,NSNull.null,@-1,@2001,@"abc",@"120abc"]) {
            doc[@"left_top_y"]=bad;
            assert(!STDecodeConfig(json(doc),1000,2000,&q,NULL,NULL));
        }
        [doc removeObjectForKey:@"left_top_y"];
        assert(!STDecodeConfig(json(doc),1000,2000,&q,NULL,NULL));
        doc[@"left_top_y"]=@120; doc[@"mode"]=@"multiple";
        assert(!STDecodeConfig(json(doc),1000,2000,&q,NULL,NULL));
        assert(STDecodeConfig([@"tl=0,0 tr=990,0 br=980,1900 bl=20,1900" dataUsingEncoding:NSUTF8StringEncoding],1000,2000,&q,&meta,&reason));
        assert(!meta && !reason);
        puts("JSON single CFG, scaling, both export formats, metadata and error cases OK");
    }
    return 0;
}
