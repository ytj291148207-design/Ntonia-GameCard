#import "STFrame.h"
#import "FrameDocument.h"
#import "STShared.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>

NSString *STSelectedFrame(void) {
    id value = CFBridgingRelease(CFPreferencesCopyAppValue(ST_FRAME_SELECTION,ST_DOMAIN));
    if (![value isKindOfClass:NSString.class]) return nil;
    return [[NSUUID alloc] initWithUUIDString:value].UUIDString;
}
NSURL *STFrameFolder(NSString *identifier) {
    NSURL *url = [NSURL fileURLWithPath:@"/var/mobile/Library/Preferences/com.netskao.screenshottools.frames" isDirectory:YES];
    if (!identifier) return url;
    NSString *uuid = [[NSUUID alloc] initWithUUIDString:identifier].UUIDString;
    return uuid ? [url URLByAppendingPathComponent:uuid isDirectory:YES] : nil;
}
NSData *STReadFile(NSURL *url, NSUInteger maximum) {
    if (!url.isFileURL) return nil;
    NSNumber *number=nil, *regular=nil, *symlink=nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![url getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:nil] || symlink.boolValue ||
        ![url getResourceValue:&number forKey:NSURLFileSizeKey error:nil] || number.unsignedLongLongValue>maximum) return nil;
    NSFileHandle *f = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    NSData *data = [f readDataUpToLength:maximum+1 error:nil];
    [f closeAndReturnError:nil];
    return data.length && data.length<=maximum && data.length==number.unsignedLongLongValue ? data : nil;
}
UIImage *STReadPNG(NSData *data, NSUInteger maxSide) {
    if (data.length<24 || data.length>ST_PNG_LIMIT || memcmp(data.bytes,"\x89PNG\r\n\x1a\n",8)) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
    if (!src) return nil;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,0,NULL));
    double w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    CGImageRef cg = NULL;
    if (w>=16 && h>=16 && MAX(w,h)<=8192 && w*h<=16000000 && CGImageSourceGetCount(src)==1) {
        if (maxSide && MAX(w,h)>maxSide) {
            NSDictionary *opts=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                                 (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(maxSide)};
            cg=CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)opts);
        } else cg=CGImageSourceCreateImageAtIndex(src,0,NULL);
    }
    CFRelease(src);
    if (!cg) return nil;
    UIImage *result = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return result;
}

UIImage *STComposite(UIImage *shot, UIImage *overlay, STQuad q) {
    if (!shot.CGImage || !overlay.CGImage) return nil;
    CGFloat w=CGImageGetWidth(overlay.CGImage), h=CGImageGetHeight(overlay.CGImage);
    if (!STValidQuad(q,w,h)) return nil;
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ context=[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO}]; });
    const int orientations[] = {1,3,8,6,2,4,5,7};
    CIImage *image=[CIImage imageWithCGImage:shot.CGImage];
    if ((NSUInteger)shot.imageOrientation<8) image=[image imageByApplyingOrientation:orientations[shot.imageOrientation]];
    CIFilter *warp=[CIFilter filterWithName:@"CIPerspectiveTransform"];
    [warp setValue:image forKey:kCIInputImageKey];
    NSArray *keys=@[@"inputTopLeft",@"inputTopRight",@"inputBottomRight",@"inputBottomLeft"];
    // CFG is top-left based; Core Image has a bottom-left origin.
    for (int i=0; i<4; i++) [warp setValue:[CIVector vectorWithX:q.p[i].x Y:h-q.p[i].y] forKey:keys[i]];
    CIImage *background=warp.outputImage;
    if (!background) return nil;
    CGRect canvas=CGRectMake(0,0,w,h);
    CIImage *shell=[CIImage imageWithCGImage:overlay.CGImage];
    CIImage *render=[shell imageByCompositingOverImage:[background imageByCroppingToRect:canvas]];
    CGImageRef result=[context createCGImage:render fromRect:canvas];
    if (!result) return nil;
    UIImage *output=[UIImage imageWithCGImage:result];
    CGImageRelease(result);
    return output;
}
UIImage *STApplySelection(UIImage *shot, NSString *identifier) {
    NSURL *folder=STFrameFolder(identifier);
    if (!folder || !identifier) return nil;
    UIImage *shell=STReadPNG(STReadFile([folder URLByAppendingPathComponent:@"frame.png"],ST_PNG_LIMIT),0);
    NSData *cfg=STReadFile([folder URLByAppendingPathComponent:@"frame.cfg"],16384);
    STQuad q;
    if (!shell || !STDecodeConfig(cfg,shell.size.width,shell.size.height,&q,NULL,NULL)) return nil;
    return STComposite(shot,shell,q);
}
