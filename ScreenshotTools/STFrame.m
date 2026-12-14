#import "STFrame.h"
#import "FrameDocument.h"
#import "STShared.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>

static BOOL STFrameAssetsExist(NSString *identifier) {
    NSURL *folder=STFrameFolder(identifier);
    BOOL directory=NO;
    if (!folder || ![NSFileManager.defaultManager fileExistsAtPath:folder.path isDirectory:&directory] || !directory) return NO;
    for (NSString *file in @[@"frame.png",@"frame.cfg"]) {
        NSURL *url=[folder URLByAppendingPathComponent:file]; NSNumber *regular=nil;
        if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue) return NO;
    }
    return YES;
}
NSString *STSelectedFrame(void) {
    NSURL *marker=[STFrameFolder(nil) URLByAppendingPathComponent:@"selected.txt"];
    if ([NSFileManager.defaultManager fileExistsAtPath:marker.path]) {
        NSData *data=STReadFile(marker,64);
        NSString *mark=data?[[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding]:nil;
        if ([mark isEqual:@"builtin"]) return nil;
        NSString *marked=[[NSUUID alloc] initWithUUIDString:mark].UUIDString;
        return STFrameAssetsExist(marked)?marked:@"invalid";
    }
    // Migrate a selection saved by earlier builds if the shared marker is absent.
    CFPreferencesAppSynchronize(ST_DOMAIN);
    id value=CFBridgingRelease(CFPreferencesCopyAppValue(ST_FRAME_SELECTION,ST_DOMAIN));
    NSString *uuid=[value isKindOfClass:NSString.class]?[[NSUUID alloc] initWithUUIDString:value].UUIDString:nil;
    if (!STFrameAssetsExist(uuid)) return uuid?@"invalid":nil;
    return uuid;
}
BOOL STSetSelectedFrame(NSString *identifier, NSError **error) {
    NSString *value=@"builtin", *uuid=nil;
    if (identifier) {
        uuid=[[NSUUID alloc] initWithUUIDString:identifier].UUIDString;
        if (!STFrameAssetsExist(uuid)) {
            if (error) *error=[NSError errorWithDomain:@"ScreenshotTools.Frame" code:1 userInfo:@{NSLocalizedDescriptionKey:@"套壳素材副本不完整，不能切换；请重新导入。"}];
            return NO;
        }
        value=uuid;
    }
    NSURL *root=STFrameFolder(nil), *marker=[root URLByAppendingPathComponent:@"selected.txt"];
    NSError *writeError=nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:&writeError] ||
        ![value writeToURL:marker atomically:YES encoding:NSASCIIStringEncoding error:&writeError]) {
        if (error) *error=writeError?:[NSError errorWithDomain:@"ScreenshotTools.Frame" code:2 userInfo:@{NSLocalizedDescriptionKey:@"无法写入共享套壳选择。"}];
        NSLog(@"[ScreenshotTools] Failed to write frame selection marker: %@",writeError);
        return NO;
    }
    NSData *check=STReadFile(marker,64);
    NSString *actual=check?[[NSString alloc] initWithData:check encoding:NSASCIIStringEncoding]:nil;
    if (![actual isEqual:value]) {
        if (error) *error=[NSError errorWithDomain:@"ScreenshotTools.Frame" code:3 userInfo:@{NSLocalizedDescriptionKey:@"套壳选择写入后校验失败。"}];
        return NO;
    }
    CFPreferencesSetAppValue(ST_FRAME_SELECTION,identifier?(__bridge CFStringRef)uuid:NULL,ST_DOMAIN);
    CFPreferencesAppSynchronize(ST_DOMAIN); // best-effort migration copy; marker is authoritative.
    NSLog(@"[ScreenshotTools] Selected %@ frame %@",identifier?@"custom":@"built-in",uuid?:@"");
    return YES;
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
    if (!folder || !identifier || [identifier isEqual:@"invalid"]) return nil;
    UIImage *shell=STReadPNG(STReadFile([folder URLByAppendingPathComponent:@"frame.png"],ST_PNG_LIMIT),0);
    NSData *cfg=STReadFile([folder URLByAppendingPathComponent:@"frame.cfg"],16384);
    STQuad q;
    if (!shell || !STDecodeConfig(cfg,shell.size.width,shell.size.height,&q,NULL,NULL)) return nil;
    return STComposite(shot,shell,q);
}
