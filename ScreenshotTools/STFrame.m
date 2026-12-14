#import "STFrame.h"
#import "FrameDocument.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>

#import <dlfcn.h>
#import <errno.h>
#import <rootless.h>
#import <unistd.h>

// Resolve relative to the installed components, not the host's home directory.
static NSString *STActivePath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *mapped=ROOT_PATH_NS(@"/Library/" ST_ACTIVE_DIR "/" ST_ACTIVE_FILE);
        // Prefer libroot's native mapping when available. A converted package
        // may have only the generic /var/jb fallback, not the actual prefix.
        if (mapped && [NSFileManager.defaultManager fileExistsAtPath:mapped.stringByDeletingLastPathComponent]) {
            path=mapped;
            return;
        }
        Dl_info info={0};
        char resolved[PATH_MAX];
        if (dladdr((const void *)&STActivePath,&info) && info.dli_fname &&
            STResolveActivePath(info.dli_fname,resolved,sizeof(resolved))==0)
            path=[NSString stringWithUTF8String:resolved];
        if (!path) path=ROOT_PATH_NS(@"/Library/" ST_ACTIVE_DIR "/" ST_ACTIVE_FILE);
    });
    return path;
}

// Use a separate one-byte preference. Never rewrite the selected PNG/CFG.
static NSURL *STPreviewFlag(void) {
    NSString *dir=STActivePath().stringByDeletingLastPathComponent;
    return dir.length?[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"STSquarePreviewEnabled"]]:nil;
}
BOOL STSquarePreviewEnabled(void) {
    NSData *data=STReadFile(STPreviewFlag(),1);
    return data.length==1 && *(const uint8_t *)data.bytes==1;
}
BOOL STSaveSquarePreview(BOOL enabled) {
    NSURL *url=STPreviewFlag();
    uint8_t value=enabled?1:0;
    NSData *data=[NSData dataWithBytes:&value length:1];
    return url && [data writeToURL:url options:NSDataWritingAtomic error:nil] && [STReadFile(url,1) isEqualToData:data];
}

@implementation STActiveFrame {
    int _fd;
    STFrameHeader _header;
}
- (instancetype)init {
    if ((self=[super init])) _fd=-1;
    return self;
}
+ (instancetype)openWithError:(NSError **)error {
    STActiveFrame *selection=[self new];
    selection->_fd=STOpenFrame(STActivePath().fileSystemRepresentation,&selection->_header);
    if (selection->_fd<0) {
        int code=errno;
        if (error) *error=[NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return nil;
    }
    return selection;
}
- (void)dealloc { if (_fd>=0) close(_fd); }
- (STFrameKind)kind { return (STFrameKind)_header.kind; }
- (NSString *)identifier {
    if (self.kind==STFrameBuiltin) return ST_BUILTIN_ID;
    return self.kind==STFrameCustom?[NSString stringWithUTF8String:_header.uuid]:nil;
}
- (UIImage *)applyOnce:(UIImage *)shot {
    if (_fd<0 || self.kind!=STFrameCustom) return nil;
    NSMutableData *png=[NSMutableData dataWithLength:_header.pngLength];
    NSMutableData *cfg=[NSMutableData dataWithLength:_header.cfgLength];
    int result=STReadFrameBytes(_fd,&_header,png.mutableBytes,cfg.mutableBytes);
    close(_fd); _fd=-1;
    if (result) return nil;
    UIImage *shell=STReadPNG(png,0);
    STQuad quad;
    if (!shell || !STDecodeConfig(cfg,shell.size.width,shell.size.height,&quad,NULL,NULL)) return nil;
    return STComposite(shot,shell,quad);
}
@end

NSString *STSelectedFrame(void) {
    return [STActiveFrame openWithError:NULL].identifier;
}
static BOOL STSelectError(NSError **error, NSInteger code, NSString *text) {
    if (error) *error=[NSError errorWithDomain:@"ScreenshotTools.Frame" code:code userInfo:@{NSLocalizedDescriptionKey:text}];
    return NO;
}
BOOL STSetSelectedFrame(NSString *identifier, NSError **error) {
    BOOL builtin=[identifier isEqualToString:ST_BUILTIN_ID];
    NSData *png=nil, *cfg=nil;
    NSString *uuid=nil;
    if (!builtin) {
        uuid=identifier?[[NSUUID alloc] initWithUUIDString:identifier].UUIDString:nil;
        if (!uuid) return STSelectError(error,1,@"请选择一套有效素材。");
        NSURL *folder=STFrameFolder(uuid);
        png=STReadFile([folder URLByAppendingPathComponent:@"frame.png"],ST_PNG_LIMIT);
        cfg=STReadFile([folder URLByAppendingPathComponent:@"frame.cfg"],ST_ACTIVE_CFG_MAX);
        UIImage *shell=STReadPNG(png,0);
        STQuad quad;
        if (!shell || !STDecodeConfig(cfg,shell.size.width,shell.size.height,&quad,NULL,NULL))
            return STSelectError(error,2,@"这套 PNG 或 CFG 不完整或不匹配，未切换。请重新导入。");
    }
    if (STPublishFrame(STActivePath().fileSystemRepresentation,uuid.UTF8String,png.bytes,png.length,cfg.bytes,cfg.length)) {
        int code=errno;
        NSString *msg=code==ENOSPC?@"剩余空间不足，未切换套壳。":
            [NSString stringWithFormat:@"无法写入套壳共享目录（%d），未切换。请确认已安装对应版本并重载桌面。",code];
        return STSelectError(error,code,msg);
    }
    if (![STSelectedFrame() isEqualToString:identifier])
        return STSelectError(error,3,@"无法确认已选素材，请重新点选。");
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
    if (!f || !number.unsignedLongLongValue) return nil;
    NSMutableData *data=[NSMutableData dataWithCapacity:number.unsignedIntegerValue];
    while (data.length<number.unsignedIntegerValue) {
        NSData *chunk=[f readDataUpToLength:number.unsignedIntegerValue-data.length error:nil];
        if (!chunk.length) break;
        [data appendData:chunk];
    }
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
