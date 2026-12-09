#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>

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
// 现在就是一个普通 UIViewController + UITableView，只保留一个空的
// -setSpecifier: 兜底（Preferences 若按 PSListController 处理也不会崩）。
//
// 素材路径解析（第一个真实存在的目录胜出）：
//   1. 模块类 STTimeoutModule 所在的 bundle —— CCSupport 刚加载的那个包，最准；
//   2. 本 dylib 自己的路径反推根目录（/var/jb 或 .jbroot-XXXX）再拼相对路径；
//   3. /var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle（无根）；
//   4. /Library/ControlCenter/Bundles/CCLightTimeModule.bundle（隐根经 libroot 重定向）。
// 全程不调用 jbroot()（不同版本 libroot 的函数签名不一致，直接 dlsym 调用有崩溃风险）。
// ---------------------------------------------------------------------------

static NSString * const kCCMaterialRelativePath = @"/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";
static NSString * const kCCBundleName = @"CCLightTimeModule.bundle";
static NSString * const kCCPrefsDylibSuffix = @"/Library/MobileSubstrate/DynamicLibraries/CCLightTimePrefs.dylib";
static NSString * const kCCModuleClassName = @"STTimeoutModule";

static NSString *gCCResolvedMaterialPath = nil;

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

static NSString *CCResolveMaterialPath(void) {
    if (gCCResolvedMaterialPath.length > 0) return gCCResolvedMaterialPath;

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];

    Class moduleClass = NSClassFromString(kCCModuleClassName);
    if (moduleClass != Nil) {
        NSString *bundlePath = [NSBundle bundleForClass:moduleClass].bundlePath;
        if (bundlePath.length > 0) [candidates addObject:bundlePath];
    }

    NSString *dylibPath = CCCurrentDylibPath();
    if (dylibPath.length > 0) {
        NSRange suffixRange = [dylibPath rangeOfString:kCCPrefsDylibSuffix];
        if (suffixRange.location != NSNotFound) {
            NSString *root = [dylibPath substringToIndex:suffixRange.location];
            [candidates addObject:[root stringByAppendingString:kCCMaterialRelativePath]];
        }
    }

    [candidates addObject:[@"/var/jb" stringByAppendingString:kCCMaterialRelativePath]];
    [candidates addObject:kCCMaterialRelativePath];

    for (NSString *candidate in candidates) {
        if (![candidate.lastPathComponent isEqualToString:kCCBundleName]) continue;
        NSLog(@"[CCLightTimePrefs] candidate=%@ exists=%d", candidate, CCIsDirectory(candidate));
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

@interface CCLightTimePrefsController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

@implementation CCLightTimePrefsController {
    UITableView *_ccTableView;
    NSTimeInterval _ccLastActionTime;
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

// Preferences 若按 PSListController 的流程设置 specifier / 父控制器，这里兜底，
// 避免因为不是 PSListController 子类而收到 unrecognized selector。
- (void)setSpecifier:(id)specifier {
}

- (void)setParentController:(id)parentController {
}

- (void)setRootController:(id)rootController {
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
}

#pragma mark UITableViewDataSource / Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 3;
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
        default: title = @"重新检测路径"; break;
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
    BOOL rootHide = CCIsRootHidePath(path);
    return [NSString stringWithFormat:
            @"把自定义图标或素材放进素材目录，替换后注销（Respring）即可生效。\n\n"
            @"当前素材目录（%@）：\n%@\n\n"
            @"隐根安装目录里 .jbroot- 后面那串编号每次重装都会变，本页会自动读取当前路径，不需要手动改。",
            rootHide ? @"隐根 roothide" : @"无根 rootless", path];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (now - _ccLastActionTime < 0.6) return;
    _ccLastActionTime = now;

    switch (indexPath.row) {
        case 0: [self cc_openMaterialFolder]; break;
        case 1: [self cc_copyMaterialPath]; break;
        default: [self cc_refreshMaterialPath]; break;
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
    [_ccTableView reloadData];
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
