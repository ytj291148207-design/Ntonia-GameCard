#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <stdlib.h>
#import <limits.h>
#import <stdarg.h>
#import <mach-o/dyld.h>

// ---------------------------------------------------------------------------
// CCLightTime 设置页（只在「设置」进程里加载）
//
// CCSupport 在「设置 → 控制中心」列表里读到本模块 Info.plist 的
// CCSPreferencesRootListController 后，会 push 这个控制器：
//     UIViewController *vc = [[cls alloc] init];
//     [self.navigationController pushViewController:vc animated:YES];
//
// 0.1.29 起不再继承 PSListController，也不使用 PSSpecifier：
//   * 旧实现重写 -init / -initWithSpecifier: 有相互递归的风险；
//   * PSSpecifier 的 identifier / buttonAction 是私有属性，版本间不保证存在；
//   * PSSpecifier 数组需要同时写回 PSListController 的 _specifiers ivar，
//     否则表格数据源与内部状态不一致。
// 现在就是一个普通 UIViewController + UITableView，只保留空的
// setSpecifier: / setParentController: 等兜底（Preferences 按老流程调用也不会崩）。
//
// 0.1.30 起素材路径解析顺序（第一个真实存在的目录胜出）：
//   0. 模块（SpringBoard 侧）上报的真实路径
//      /var/mobile/Library/Preferences/com.ytj.cclighttime.materialpath.plist
//      —— 隐根下只有 libroot 生效的进程才解析得出 .jbroot-XXXX 真实路径，
//      「设置」进程拿不到，所以让 SpringBoard 算好写下来；
//   1. 已加载镜像路径里出现的 .jbroot-XXXX（libroot 若被注入本进程可直接拿到）；
//   2. STTimeoutModule 所在 bundle（本进程若也加载了模块）；
//   3. 本 dylib 自己的路径反推根目录再拼 /Library/ControlCenter/Bundles/...；
//   4. 扫描 /var/containers/Bundle/Application/.jbroot-* 逐个试；
//   5. /var/jb/...（无根真实软链）、/Library/...（隐根经 libroot 重定向）。
// 全程不调用 jbroot()（不同版本 libroot 的函数签名不一致，直接 dlsym 调用有崩溃风险）。
// ---------------------------------------------------------------------------

static NSString * const kCCMaterialRelativePath = @"/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";
static NSString * const kCCBundleName = @"CCLightTimeModule.bundle";
static NSString * const kCCPrefsDylibSuffix = @"/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.dylib";
static NSString * const kCCModuleClassName = @"STTimeoutModule";
static NSString * const kCCPublishedPathPlist = @"/var/mobile/Library/Preferences/com.ytj.cclighttime.materialpath.plist";

static NSString *gCCResolvedMaterialPath = nil;
static NSString *gCCResolvedSource = nil;
static NSMutableArray<NSString *> *gCCDiagnostics = nil;

#pragma mark - 基础工具

static void CCDiag(NSString *format, ...) {
    if (gCCDiagnostics == nil) gCCDiagnostics = [NSMutableArray array];
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [gCCDiagnostics addObject:line];
    NSLog(@"[CCLightTimePrefs] %@", line);
}

static BOOL CCIsDirectory(NSString *path) {
    if (path.length == 0) return NO;
    BOOL isDirectory = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory];
    return exists && isDirectory;
}

static BOOL CCBundleExists(NSString *path) {
    if (path.length == 0) return NO;
    if (![path.lastPathComponent isEqualToString:kCCBundleName]) return NO;
    return CCIsDirectory(path);
}

static NSString *CCCurrentDylibPath(void) {
    Dl_info info;
    memset(&info, 0, sizeof(info));
    if (dladdr((const void *)&CCCurrentDylibPath, &info) == 0 || info.dli_fname == NULL) return nil;
    return [NSString stringWithUTF8String:info.dli_fname];
}

// 从已加载镜像的路径里提取 .jbroot-XXXX 根目录（隐根 libroot 被注入时有效）。
static NSString *CCRootFromLoadedImages(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL) continue;
        NSString *image = [NSString stringWithUTF8String:name];
        if (image.length == 0) continue;
        NSRange range = [image rangeOfString:@".jbroot-"];
        if (range.location == NSNotFound) continue;
        NSString *root = [image substringToIndex:range.location];
        if ([root hasSuffix:@"/"]) root = [root substringToIndex:root.length - 1];
        if (root.length > 0) return root;
    }
    return nil;
}

// 逐个试 /var/containers/Bundle/Application/.jbroot-*（隐根真实安装位置）。
static NSString *CCScanForMaterialBundle(NSString **outSource) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *parents = @[@"/var/containers/Bundle/Application",
                                     @"/private/var/containers/Bundle/Application"];
    NSUInteger jbrootCount = 0;

    for (NSString *parent in parents) {
        NSError *error = nil;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:parent error:&error];
        CCDiag(@"扫描 %@ -> %lu 项%@", parent, (unsigned long)entries.count,
               error ? [NSString stringWithFormat:@"（%@）", error.localizedDescription] : @"");
        if (entries.count == 0) continue;
        NSArray<NSString *> *sorted = [entries sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *entry in sorted) {
            if (![entry hasPrefix:@".jbroot-"]) continue;
            jbrootCount++;
            NSString *candidate = [[parent stringByAppendingPathComponent:entry]
                                   stringByAppendingString:kCCMaterialRelativePath];
            CCDiag(@"  候选 %@ (存在=%d)", candidate, CCBundleExists(candidate));
            if (CCBundleExists(candidate)) {
                if (outSource) *outSource = @"扫描 .jbroot";
                return candidate;
            }
        }
    }
    CCDiag(@"未发现可用的 .jbroot-* 目录（共 %lu 个）", (unsigned long)jbrootCount);

    for (NSString *root in @[@"/var/jb", @""]) {
        NSString *candidate = [root stringByAppendingString:kCCMaterialRelativePath];
        CCDiag(@"  兜底 %@ (存在=%d)", candidate, CCBundleExists(candidate));
        if (CCBundleExists(candidate)) {
            if (outSource) *outSource = @"固定路径";
            return candidate;
        }
    }
    return nil;
}

#pragma mark - 路径解析

static NSString *CCResolveMaterialPath(void) {
    if (gCCResolvedMaterialPath.length > 0) return gCCResolvedMaterialPath;

    gCCDiagnostics = [NSMutableArray array];
    NSString *found = nil;
    NSString *source = nil;

    // 0. 模块（SpringBoard）上报的真实路径
    NSDictionary *published = [NSDictionary dictionaryWithContentsOfFile:kCCPublishedPathPlist];
    NSString *publishedPath = [published[@"bundlePath"] isKindOfClass:[NSString class]] ? published[@"bundlePath"] : nil;
    NSString *publishedJBRoot = [published[@"jbroot"] isKindOfClass:[NSString class]] ? published[@"jbroot"] : nil;
    CCDiag(@"模块上报: %@ (存在=%d)", publishedPath.length > 0 ? publishedPath : @"(无)", CCBundleExists(publishedPath));
    if (CCBundleExists(publishedPath)) {
        found = publishedPath;
        source = @"模块上报";
    }
    if (found == nil && publishedJBRoot.length > 0) {
        NSString *candidate = [publishedJBRoot stringByAppendingString:kCCMaterialRelativePath];
        CCDiag(@"上报 jbroot: %@ (存在=%d)", candidate, CCBundleExists(candidate));
        if (CCBundleExists(candidate)) {
            found = candidate;
            source = @"模块上报 jbroot";
        }
    }

    // 1. 已加载镜像里的 .jbroot-
    if (found == nil) {
        NSString *root = CCRootFromLoadedImages();
        CCDiag(@"已加载镜像 jbroot: %@", root.length > 0 ? root : @"(无)");
        if (root.length > 0) {
            NSString *candidate = [root stringByAppendingString:kCCMaterialRelativePath];
            CCDiag(@"镜像推断: %@ (存在=%d)", candidate, CCBundleExists(candidate));
            if (CCBundleExists(candidate)) {
                found = candidate;
                source = @"镜像路径";
            }
        }
    }

    // 2. 模块类所在 bundle
    if (found == nil) {
        Class moduleClass = NSClassFromString(kCCModuleClassName);
        NSString *bundlePath = (moduleClass != Nil) ? [NSBundle bundleForClass:moduleClass].bundlePath : nil;
        CCDiag(@"模块类 bundle: %@", bundlePath.length > 0 ? bundlePath : @"(本进程未加载)");
        if (CCBundleExists(bundlePath)) {
            found = bundlePath;
            source = @"模块 bundle";
        }
    }

    // 3. 本 dylib 路径反推根目录
    if (found == nil) {
        NSString *dylibPath = CCCurrentDylibPath();
        CCDiag(@"本 dylib: %@", dylibPath.length > 0 ? dylibPath : @"(未知)");
        NSRange suffix = [dylibPath rangeOfString:kCCPrefsDylibSuffix];
        if (suffix.location != NSNotFound) {
            NSString *candidate = [[dylibPath substringToIndex:suffix.location]
                                   stringByAppendingString:kCCMaterialRelativePath];
            CCDiag(@"dylib 反推: %@ (存在=%d)", candidate, CCBundleExists(candidate));
            if (CCBundleExists(candidate)) {
                found = candidate;
                source = @"dylib 反推";
            }
        }
    }

    // 4. 扫描 .jbroot-* 与固定前缀
    if (found == nil) {
        NSString *scanSource = nil;
        NSString *candidate = CCScanForMaterialBundle(&scanSource);
        if (candidate.length > 0) {
            found = candidate;
            source = scanSource;
        }
    }

    if (found.length > 0) {
        gCCResolvedMaterialPath = found;
        gCCResolvedSource = source.length > 0 ? source : @"自动检测";
    } else {
        gCCResolvedMaterialPath = [@"/var/jb" stringByAppendingString:kCCMaterialRelativePath];
        gCCResolvedSource = @"未找到";
    }
    CCDiag(@"最终路径: %@（来源：%@）", gCCResolvedMaterialPath, gCCResolvedSource);
    return gCCResolvedMaterialPath;
}

static NSString *CCSchemeLabel(NSString *path) {
    if ([path rangeOfString:@".jbroot-"].location != NSNotFound) return @"隐根 roothide";
    if ([path hasPrefix:@"/var/jb"] || [path hasPrefix:@"/private/preboot"]) return @"无根 rootless";
    return @"路径待确认";
}

static NSString *CCDiagnosticsText(void) {
    NSMutableString *text = [NSMutableString string];
    [text appendString:@"CCLightTime 路径诊断\n"];
    [text appendFormat:@"系统: %@ %@\n", UIDevice.currentDevice.systemName, UIDevice.currentDevice.systemVersion];
    [text appendFormat:@"最终路径: %@\n来源: %@\n", CCResolveMaterialPath(), gCCResolvedSource ?: @"?"];
    [text appendString:@"\n--- 解析记录 ---\n"];
    for (NSString *line in gCCDiagnostics) {
        [text appendFormat:@"%@\n", line];
    }
    return text;
}

#pragma mark - 设置页

@interface CCLightTimePrefsController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

@implementation CCLightTimePrefsController {
    UITableView *_ccTableView;
    NSTimeInterval _ccLastActionTime;
    BOOL _ccDidAutoRefresh;
}

- (void)setSpecifier:(id)specifier {
}

- (void)setParentController:(id)parentController {
}

- (void)setRootController:(id)rootController {
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"自动锁定";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    UITableView *tableView = [[UITableView alloc] initWithFrame:self.view.bounds
                                                          style:UITableViewStyleInsetGrouped];
    tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tableView.backgroundColor = [UIColor clearColor];
    tableView.dataSource = self;
    tableView.delegate = self;
    tableView.rowHeight = 46.0;
    [self.view addSubview:tableView];
    _ccTableView = tableView;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 模块可能刚在 SpringBoard 里加载完、还没来得及上报路径，
    // 停 1 秒再检测一次，避免看到「目录不存在」的误报。
    if (_ccDidAutoRefresh) return;
    _ccDidAutoRefresh = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!CCIsDirectory(CCResolveMaterialPath())) {
            gCCResolvedMaterialPath = nil;
            gCCResolvedSource = nil;
            [self->_ccTableView reloadData];
        }
    });
}

#pragma mark UITableViewDataSource / Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 4;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString * const identifier = @"cc.action";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    }

    NSString *title = nil;
    switch (indexPath.row) {
        case 0: title = @"用 Filza 打开素材目录"; break;
        case 1: title = @"复制素材路径"; break;
        case 2: title = @"重新检测路径"; break;
        default: title = @"复制诊断信息"; break;
    }
    cell.textLabel.text = title;
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.textColor = [UIColor systemBlueColor];
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    NSString *path = CCResolveMaterialPath();
    BOOL exists = CCIsDirectory(path);
    NSString *scheme = CCSchemeLabel(path);

    if (!exists) {
        return [NSString stringWithFormat:
                @"暂未定位到素材目录（%@）。\n\n"
                @"请先打开一次控制中心，让模块在桌面上加载一次，再点上面的「重新检测路径」。\n"
                @"如果仍不行，点「复制诊断信息」把内容发给我。",
                scheme];
    }

    return [NSString stringWithFormat:
            @"把自定义图标或素材放进素材目录，替换后注销（Respring）即可生效。\n\n"
            @"当前素材目录（%@）：\n%@\n\n"
            @"路径来源：%@。隐根安装目录里 .jbroot- 后面那串编号每次重装都会变，本页自动跟随，不需要手动改。",
            scheme, path, gCCResolvedSource.length > 0 ? gCCResolvedSource : @"自动检测"];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (now - _ccLastActionTime < 0.6) return;
    _ccLastActionTime = now;

    switch (indexPath.row) {
        case 0: [self cc_openMaterialFolder]; break;
        case 1: [self cc_copyMaterialPath]; break;
        case 2: [self cc_refreshMaterialPath]; break;
        default: [self cc_copyDiagnostics]; break;
    }
}

#pragma mark 动作

- (void)cc_openMaterialFolder {
    NSString *path = CCResolveMaterialPath();
    if (!CCIsDirectory(path)) {
        [self cc_presentMissingDirectoryAlert:path];
        return;
    }
    [self cc_openPathInFilza:path];
}

- (void)cc_copyMaterialPath {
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
    gCCResolvedMaterialPath = nil;
    gCCResolvedSource = nil;
    [_ccTableView reloadData];
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator impactOccurred];
}

- (void)cc_copyDiagnostics {
    [UIPasteboard generalPasteboard].string = CCDiagnosticsText();
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator impactOccurred];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制诊断信息"
                                                                   message:@"如果路径不对，把这段内容发给我即可。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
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
                                                                            @"隐根设备请先打开一次控制中心，让模块在桌面上加载一次，"
                                                                            @"再回来点「重新检测路径」。",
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
