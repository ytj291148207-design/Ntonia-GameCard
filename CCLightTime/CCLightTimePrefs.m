#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <string.h>

// ---------------------------------------------------------------------------
// CCLightTime 设置页（只在「设置」进程里加载）
//
// CCSupport 在「设置 → 控制中心」列表里读到本模块 Info.plist 的
// CCSPreferencesRootListController 后，会 push 这个控制器：
//     PSListController *vc = [[cls alloc] init];
//     [self.navigationController pushViewController:vc animated:YES];
//
// 页面只做一件事：用 Filza 打开当前安装位置里的素材目录。
//
// 隐根（roothide）把越狱根目录放在
//     /var/containers/Bundle/Application/.jbroot-XXXXXXXXXXXX/
// 里，.jbroot- 后面那串十六进制每次重装都会变，所以这里不写死路径，
// 按下面的顺序动态解析（第一个真实存在的目录胜出）：
//   1. 模块类 STTimeoutModule 所在的 bundle —— 就是 CCSupport 刚加载的那个包；
//   2. roothide libroot 的 jbroot() 函数把 /Library/... 转成真实路径；
//   3. 本 dylib 自己的路径反推根目录（/var/jb 或 .jbroot-XXXX）再拼相对路径；
//   4. /var/jb/... 兜底（无根）。
// 无根设备 1、3、4 都会落到 /var/jb/Library/ControlCenter/Bundles/...
// ---------------------------------------------------------------------------

static NSString * const kCCMaterialRelativePath = @"/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";
static NSString * const kCCBundleName = @"CCLightTimeModule.bundle";
static NSString * const kCCPrefsDylibSuffix = @"/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.dylib";
static NSString * const kCCModuleClassName = @"STTimeoutModule";

// Preferences.framework 在「设置」进程里一定是已加载的，这里只声明用到的部分，
// 符号交给 -undefined dynamic_lookup 在运行时解析。
@interface PSSpecifier : NSObject
+ (instancetype)emptyGroupSpecifier;
+ (instancetype)preferenceSpecifierNamed:(NSString *)name
                                 target:(id)target
                                    set:(SEL)setter
                                    get:(SEL)getter
                                 detail:(Class)detail
                                   cell:(NSInteger)cell
                                   edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
@property (nonatomic, assign) SEL buttonAction;
@property (nonatomic, copy) NSString *identifier;
@end

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)reloadSpecifiers;
@end

enum {
    kCCPSGroupCell = 0,
    kCCPSButtonCell = 2,
};

#pragma mark - 路径解析

static BOOL CCIsDirectory(NSString *path) {
    if (path.length == 0) return NO;
    BOOL isDirectory = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory];
    return exists && isDirectory;
}

static NSString *CCCurrentDylibPath(void) {
    Dl_info info;
    memset(&info, 0, sizeof(info));
    if (dladdr((const void *)&CCCurrentDylibPath, &info) == 0 || info.dli_fname == NULL) return nil;
    return [NSString stringWithUTF8String:info.dli_fname];
}

// roothide libroot 导出：NSString *jbroot(NSString *path)
static NSString *CCJBRootPath(void) {
    typedef NSString *(*CCJBRootFunction)(NSString *);
    static CCJBRootFunction function = NULL;
    static BOOL lookedUp = NO;
    if (!lookedUp) {
        lookedUp = YES;
        function = (CCJBRootFunction)dlsym(RTLD_DEFAULT, "jbroot");
    }
    if (function == NULL) return nil;
    NSString *converted = function(kCCMaterialRelativePath);
    return [converted isKindOfClass:[NSString class]] ? converted : nil;
}

static NSString *gCCResolvedMaterialPath = nil;

static NSString *CCResolveMaterialPath(void) {
    if (gCCResolvedMaterialPath.length > 0) return gCCResolvedMaterialPath;

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];

    Class moduleClass = NSClassFromString(kCCModuleClassName);
    if (moduleClass != Nil) {
        NSString *bundlePath = [NSBundle bundleForClass:moduleClass].bundlePath;
        if (bundlePath.length > 0) [candidates addObject:bundlePath];
    }

    NSString *jbrootPath = CCJBRootPath();
    if (jbrootPath.length > 0) [candidates addObject:jbrootPath];

    NSString *dylibPath = CCCurrentDylibPath();
    NSRange suffixRange = dylibPath.length > 0 ? [dylibPath rangeOfString:kCCPrefsDylibSuffix] : NSMakeRange(NSNotFound, 0);
    if (suffixRange.location != NSNotFound) {
        NSString *root = [dylibPath substringToIndex:suffixRange.location];
        [candidates addObject:[root stringByAppendingString:kCCMaterialRelativePath]];
    }

    [candidates addObject:[@"/var/jb" stringByAppendingString:kCCMaterialRelativePath]];
    [candidates addObject:kCCMaterialRelativePath];

    for (NSString *candidate in candidates) {
        if (![candidate.lastPathComponent isEqualToString:kCCBundleName]) continue;
        if (CCIsDirectory(candidate)) {
            gCCResolvedMaterialPath = candidate;
            return candidate;
        }
    }
    return candidates.firstObject ?: kCCMaterialRelativePath;
}

static BOOL CCIsRootHidePath(NSString *path) {
    return [path rangeOfString:@".jbroot-"].location != NSNotFound;
}

#pragma mark - 设置页

@interface CCLightTimePrefsController : PSListController
@end

@implementation CCLightTimePrefsController {
    NSArray *_ccSpecifiers;
    NSTimeInterval _ccLastActionTime;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = @"自动锁定";
    }
    return self;
}

// 个别系统版本会用 initWithSpecifier: 创建详情控制器。
- (instancetype)initWithSpecifier:(PSSpecifier *)specifier {
    return [self init];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"自动锁定";
}

- (NSArray *)specifiers {
    if (_ccSpecifiers != nil) return _ccSpecifiers;

    NSMutableArray *specifiers = [NSMutableArray array];

    PSSpecifier *actionsGroup = [PSSpecifier emptyGroupSpecifier];
    [actionsGroup setProperty:@"把自定义图标或素材放进素材目录，替换后注销（Respring）即可生效。"
                       forKey:@"footerText"];
    [specifiers addObject:actionsGroup];

    PSSpecifier *open = [PSSpecifier preferenceSpecifierNamed:@"用 Filza 打开素材目录"
                                                       target:self
                                                          set:NULL
                                                          get:NULL
                                                       detail:Nil
                                                         cell:kCCPSButtonCell
                                                         edit:Nil];
    open.identifier = @"cc.openMaterial";
    [open setProperty:@YES forKey:@"enabled"];
    open.buttonAction = @selector(cc_openMaterialFolder);
    [specifiers addObject:open];

    PSSpecifier *copy = [PSSpecifier preferenceSpecifierNamed:@"复制素材路径"
                                                       target:self
                                                          set:NULL
                                                          get:NULL
                                                       detail:Nil
                                                         cell:kCCPSButtonCell
                                                         edit:Nil];
    copy.identifier = @"cc.copyMaterialPath";
    [copy setProperty:@YES forKey:@"enabled"];
    copy.buttonAction = @selector(cc_copyMaterialPath);
    [specifiers addObject:copy];

    PSSpecifier *refresh = [PSSpecifier preferenceSpecifierNamed:@"重新检测路径"
                                                          target:self
                                                             set:NULL
                                                             get:NULL
                                                          detail:Nil
                                                            cell:kCCPSButtonCell
                                                            edit:Nil];
    refresh.identifier = @"cc.refreshMaterialPath";
    [refresh setProperty:@YES forKey:@"enabled"];
    refresh.buttonAction = @selector(cc_refreshMaterialPath);
    [specifiers addObject:refresh];

    PSSpecifier *pathGroup = [PSSpecifier emptyGroupSpecifier];
    [pathGroup setProperty:[self cc_pathDescription] forKey:@"footerText"];
    [specifiers addObject:pathGroup];

    _ccSpecifiers = [specifiers copy];
    return _ccSpecifiers;
}

- (void)reloadSpecifiers {
    _ccSpecifiers = nil;
    [super reloadSpecifiers];
}

#pragma mark 路径文案

- (NSString *)cc_pathDescription {
    NSString *path = CCResolveMaterialPath();
    NSString *scheme = CCIsRootHidePath(path) ? @"隐根 roothide" : @"无根 rootless";
    return [NSString stringWithFormat:
            @"当前素材目录（%@）：\n%@\n\n"
            @"隐根安装目录里 .jbroot- 后面那串编号每次重装都会变，本页会自动读取当前路径，不需要手动改。",
            scheme, path];
}

#pragma mark 按钮

- (BOOL)cc_actionAllowed {
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (now - _ccLastActionTime < 0.6) return NO;
    _ccLastActionTime = now;
    return YES;
}

- (void)cc_openMaterialFolder {
    if (![self cc_actionAllowed]) return;
    NSString *path = CCResolveMaterialPath();
    if (!CCIsDirectory(path)) {
        [self cc_presentMissingDirectoryAlert:path];
        return;
    }
    [self cc_openPathInFilza:path];
}

- (void)cc_copyMaterialPath {
    if (![self cc_actionAllowed]) return;
    NSString *path = CCResolveMaterialPath();
    [UIPasteboard generalPasteboard].string = path;
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator impactOccurred];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制素材路径"
                                                                   message:path
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)cc_refreshMaterialPath {
    if (![self cc_actionAllowed]) return;
    gCCResolvedMaterialPath = nil;
    [self reloadSpecifiers];
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator impactOccurred];
}

#pragma mark Filza

- (NSURL *)cc_filzaURLWithPrefix:(NSString *)prefix path:(NSString *)path {
    NSCharacterSet *allowed = [NSCharacterSet URLPathAllowedCharacterSet];
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    if (encoded.length == 0) return nil;
    return [NSURL URLWithString:[prefix stringByAppendingString:encoded]];
}

- (void)cc_openPathInFilza:(NSString *)path {
    // Filza 官方支持两种写法：filza://view/<path> 与 filza://<path>。
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSURL *viewURL = [self cc_filzaURLWithPrefix:@"filza://view" path:path];
    if (viewURL != nil) [urls addObject:viewURL];
    NSURL *plainURL = [self cc_filzaURLWithPrefix:@"filza://" path:path];
    if (plainURL != nil) [urls addObject:plainURL];
    [self cc_tryOpenURLs:urls atIndex:0 path:path];
}

- (void)cc_tryOpenURLs:(NSArray<NSURL *> *)urls atIndex:(NSUInteger)index path:(NSString *)path {
    if (index >= urls.count) {
        [self cc_presentFilzaUnavailableAlert:path];
        return;
    }
    UIApplication *application = [UIApplication sharedApplication];
    if (![application respondsToSelector:@selector(openURL:options:completionHandler:)]) {
        [self cc_presentFilzaUnavailableAlert:path];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [application openURL:urls[index] options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf cc_tryOpenURLs:urls atIndex:index + 1 path:path];
        });
    }];
}

#pragma mark 提示

- (void)cc_presentMissingDirectoryAlert:(NSString *)path {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"素材目录不存在"
                                                                   message:[NSString stringWithFormat:
                                                                            @"没有找到：\n%@\n\n"
                                                                            @"如果刚重装过，请先回到控制中心添加一次模块，再重新打开本页。",
                                                                            path]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [UIPasteboard generalPasteboard].string = path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)cc_presentFilzaUnavailableAlert:(NSString *)path {
    [UIPasteboard generalPasteboard].string = path;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"打不开 Filza"
                                                                   message:[NSString stringWithFormat:
                                                                            @"设备上可能没有安装 Filza。素材路径已复制：\n%@",
                                                                            path]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
