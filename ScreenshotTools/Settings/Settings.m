#import <Preferences/PSViewController.h>
#import "../STShared.h"
#import "STFrameUI.h"

// Do not depend on PSListController's plist parser or its specifier cache.
@interface ScreenshotToolsSettingsController : PSViewController <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic, strong) UITableView *toolsTable;
@property(nonatomic, strong) UISwitch *frameSwitch;
@property(nonatomic, strong) UISwitch *pairSwitch;
@property(nonatomic, strong) UISwitch *squareSwitch;
@end

@implementation ScreenshotToolsSettingsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"截图工具";
    self.frameSwitch = [self makeSwitch:@"套壳"];
    self.pairSwitch = [self makeSwitch:@"左右拼图"];
    self.squareSwitch = [self makeSwitch:@"正方形截图预览"];
    UITableView *table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    table.dataSource = self;
    table.delegate = self;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 52;
    self.toolsTable = table;
    [self.view addSubview:table];
    [self refreshSwitches];
}
- (UISwitch *)makeSwitch:(NSString *)label {
    UISwitch *toggle = [UISwitch new];
    toggle.accessibilityLabel = label;
    [toggle addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
    return toggle;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshSwitches];
}
- (void)refreshSwitches {
    CFPreferencesAppSynchronize(ST_DOMAIN);
    self.frameSwitch.on = STEnabled(ST_FRAME_KEY);
    self.pairSwitch.on = STEnabled(ST_PAIR_KEY);
    self.squareSwitch.on = STSquarePreviewEnabled();
    [self.toolsTable reloadData];
}
- (void)toggleChanged:(UISwitch *)sender {
    if (sender == self.squareSwitch) {
        if (!STSaveSquarePreview(sender.on)) {
            [sender setOn:STSquarePreviewEnabled() animated:YES];
            UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"截图预览" message:@"无法保存预览开关，请检查插件安装和共享目录权限。" preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        } else STPost(ST_CHANGED);
        return;
    }
    CFStringRef key = sender == self.frameSwitch ? ST_FRAME_KEY : ST_PAIR_KEY;
    CFPreferencesSetAppValue(key, sender.on ? kCFBooleanTrue : kCFBooleanFalse, ST_DOMAIN);
    CFPreferencesAppSynchronize(ST_DOMAIN);
    STPost(ST_CHANGED);
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return 3; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return section ? 1 : 2; }
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (section == 2) return @"系统预览";
    return section == 0 ? @"单张截图" : @"连续截图";
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    if (section == 2) return @"默认关闭。开启后，左下角缩略图居中显示为 1:1，编辑和保存仍使用完整截图。关闭后恢复系统比例。";
    return section == 0 ? @"在截图预览旁点「套壳」，为当前截图添加所选外框，另存到照片。原图不变。"
                        : @"趁预览还在时连续截两张，点「左右拼图」另存。控制中心的「截图拼图」只控制这个按键。";
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section==0 && path.row==1) {
        STFrameLibraryController *library=[[STFrameLibraryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:library animated:YES];
    }
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (path.section==0 && path.row==1) {
        UIListContentConfiguration *content=[UIListContentConfiguration valueCellConfiguration];
        content.text=@"套壳选择";
        content.image=[UIImage systemImageNamed:@"rectangle.on.rectangle"];
        NSString *uid=STSelectedFrame();
        BOOL builtin=[uid isEqualToString:ST_BUILTIN_ID];
        NSData *text=uid && !builtin?STReadFile([STFrameFolder(uid) URLByAppendingPathComponent:@"name.txt"],1024):nil;
        content.secondaryText=!uid?@"请点选素材":builtin?@"内置深色手机壳":
            ([[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding]?:@"自定义");
        cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
        cell.contentConfiguration=content;
        return cell;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIListContentConfiguration *content = [cell defaultContentConfiguration];
    if (path.section==2) {
        content.text=@"正方形截图预览";
        content.image=[UIImage systemImageNamed:@"square.dashed"];
        cell.contentConfiguration=content;
        cell.accessoryView=self.squareSwitch;
        return cell;
    }
    content.text = path.section == 0 ? @"显示套壳按键" : @"显示左右拼图按键";
    content.image = [UIImage systemImageNamed:path.section == 0 ? @"iphone" : @"rectangle.split.2x1"];
    cell.contentConfiguration = content;
    cell.accessoryView = path.section == 0 ? self.frameSwitch : self.pairSwitch;
    return cell;
}
@end
