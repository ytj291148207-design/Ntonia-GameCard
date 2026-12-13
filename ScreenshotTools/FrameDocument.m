#import "FrameDocument.h"
#include <math.h>

static BOOL fail(NSString **reason, NSString *text) {
    if (reason) *reason=text;
    return NO;
}
static BOOL numeric(id v, double *out) {
    double d;
    if ([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v)!=CFBooleanGetTypeID()) {
        d=[v doubleValue];
    } else if ([v isKindOfClass:NSString.class]) {
        NSScanner *scanner=[NSScanner scannerWithString:v];
        scanner.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        if (![scanner scanDouble:&d] || !scanner.isAtEnd) return NO;
    } else return NO;
    if (!isfinite(d)) return NO;
    *out=d;
    return YES;
}

// JSON keys are named, not ordered. In particular bottom-right precedes bottom-left in STQuad.
static NSArray<NSString *> *keys(void) {
    return @[@"left_top",@"right_top",@"right_bottom",@"left_bottom"];
}
BOOL STDecodeConfig(NSData *data, double w, double h, STQuad *quad, NSDictionary **source, NSString **reason) {
    if (source) *source=nil;
    if (reason) *reason=nil;
    if (!quad || !data.length || data.length>16384 || !(w>0 && h>0))
        return fail(reason,@"CFG 为空、超过 16 KiB，或图片尺寸无效。");
    if (STParseCFG(data.bytes,data.length,w,h,quad)) return YES;
    id doc=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![doc isKindOfClass:NSDictionary.class])
        return fail(reason,@"请使用 JSON 单屏 CFG、tl/tr/br/bl 四点或 x/y/width/height 矩形，并检查坐标是否超出图片。");
    NSDictionary *d=doc;
    if (d[@"mode"] && (![d[@"mode"] isKindOfClass:NSString.class] || [d[@"mode"] caseInsensitiveCompare:@"single"]!=NSOrderedSame))
        return fail(reason,@"目前只支持 single 单屏模板。");
    double tw=w,th=h;
    if (d[@"template_width"] || d[@"template_height"]) {
        if (!numeric(d[@"template_width"],&tw) || !numeric(d[@"template_height"],&th) || tw<1 || th<1 || tw>100000 || th>100000)
            return fail(reason,@"CFG 的 template_width 或 template_height 无效。");
        if (fabs(tw*h-th*w)>0.005*tw*h)
            return fail(reason,[NSString stringWithFormat:@"CFG 模板为 %.0f × %.0f，PNG 为 %.0f × %.0f，宽高比不同。请确认是否配套。",tw,th,w,h]);
    }
    STQuad q={0};
    NSArray *corners=keys();
    for (int i=0;i<4;i++) {
        NSString *k=corners[i]; double x,y;
        if (!numeric(d[[k stringByAppendingString:@"_x"]],&x) || !numeric(d[[k stringByAppendingString:@"_y"]],&y))
            return fail(reason,[NSString stringWithFormat:@"CFG 缺少 %@ 坐标或数值无效。",k]);
        if (x<0 || x>tw || y<0 || y>th)
            return fail(reason,[NSString stringWithFormat:@"%@ 坐标不在 %.0f × %.0f 模板内。",k,tw,th]);
        q.p[i]=(STPixel){x/tw*w,y/th*h};
        if (tw==w) q.p[i].x=x;
        if (th==h) q.p[i].y=y;
    }
    if (!STValidQuad(q,w,h)) return fail(reason,@"四角交叉、重叠或顺序错误，请检查左右和上下坐标。");
    *quad=q;
    if (source) *source=d;
    return YES;
}

NSData *STEncodeSingle(STQuad quad, double w, double h, NSString *name, NSString *author) {
    if (!STValidQuad(quad,w,h)) return nil;
    NSMutableDictionary *d=[@{@"name":name?:@"Frame",@"author":author?:@"",@"mode":@"single",
        @"template_width":@(w),@"template_height":@(h)} mutableCopy];
    NSArray *corners=keys();
    for (int i=0;i<4;i++) {
        NSString *k=corners[i];
        d[[k stringByAppendingString:@"_x"]]=@(quad.p[i].x);
        d[[k stringByAppendingString:@"_y"]]=@(quad.p[i].y);
    }
    NSData *data=[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:nil];
    return data.length<=16384?data:nil;
}
