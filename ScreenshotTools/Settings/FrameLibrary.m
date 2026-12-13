#import "STFrameUI.h"
#import "../STShared.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface STFrameLibraryController () <UIDocumentPickerDelegate>
@property(nonatomic,strong) NSMutableArray<NSDictionary *> *items;
@property(nonatomic,copy) NSString *selection;
@property(nonatomic) BOOL pair;
@end

@implementation STFrameLibraryController
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"套壳选择";
    self.tableView.rowHeight=60;
    self.items=[NSMutableArray array];
    self.selection=STSelectedFrame();
    NSArray *urls=[NSFileManager.defaultManager contentsOfDirectoryAtURL:STFrameFolder(nil) includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    for (NSURL *url in urls) {
        NSString *uid=[[NSUUID alloc] initWithUUIDString:url.lastPathComponent].UUIDString;
        if (!uid) continue;
        NSData *text=STReadFile([url URLByAppendingPathComponent:@"name.txt"],1024);
        NSString *name=[[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding];
        if (name.length) [self.items addObject:@{@"id":uid,@"name":name}];
    }
    [self.items sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return 2; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return section ? self.items.count+1 : 2;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    return section ? @"我的套壳" : @"添加素材";
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    return section ? @"点名称切换素材，点右侧 ⓘ 重新定位或导出 CFG。左滑可删除本地副本。" : @"从「文件」选取素材。已有配置请同时选中一张 PNG 和一份 CFG；没有配置只需选 PNG，手动对齐四角。";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *c=cell.defaultContentConfiguration;
    if (!path.section) {
        c.text=path.row?@"导入 PNG + CFG":@"只选 PNG，生成 CFG";
        c.image=[UIImage systemImageNamed:path.row?@"folder.badge.plus":@"viewfinder"];
        cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
    } else {
        NSDictionary *item=path.row?self.items[path.row-1]:nil;
        BOOL on=item?[self.selection isEqual:item[@"id"]]:!self.selection;
        c.text=item?item[@"name"]:@"内置深色手机壳";
        c.image=[UIImage systemImageNamed:on?@"checkmark.circle.fill":@"circle"];
        c.imageProperties.tintColor=on?UIColor.systemBlueColor:UIColor.tertiaryLabelColor;
        if (on) cell.accessibilityTraits|=UIAccessibilityTraitSelected;
        if (item) cell.accessoryType=UITableViewCellAccessoryDetailButton;
    }
    cell.contentConfiguration=c; return cell;
}
- (BOOL)choose:(NSString *)uid {
    CFPreferencesSetAppValue(ST_FRAME_SELECTION,(__bridge CFStringRef)uid,ST_DOMAIN);
    if (!CFPreferencesAppSynchronize(ST_DOMAIN)) { STAlert(self,@"无法写入选择，请检查设置权限。"); return NO; }
    self.selection=uid; STPost(ST_CHANGED); [self.tableView reloadData]; return YES;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section) { [self choose:path.row?self.items[path.row-1][@"id"]:nil]; return; }
    self.pair=path.row==1;
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[self.pair?UTTypeData:UTTypePNG] asCopy:YES];
    picker.delegate=self; picker.allowsMultipleSelection=self.pair;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSData *png=nil,*cfg=nil; NSString *name=nil;
    for (NSURL *url in urls) {
        NSString *ext=url.pathExtension.lowercaseString;
        if ([ext isEqual:@"png"]) {
            png=STReadFile(url,ST_PNG_LIMIT); name=url.lastPathComponent.stringByDeletingPathExtension;
        } else if ([ext isEqual:@"cfg"]) cfg=STReadFile(url,16384);
    }
    BOOL pair=self.pair;
    void (^open)(void)=^{
        if (!png || (pair && !cfg) || urls.count!=(pair?2:1)) {
            STAlert(self,pair?@"请同时选中一张 PNG 和一份 CFG。PNG ≤ 24 MiB，CFG ≤ 16 KiB。":@"请选一张不超过 24 MiB 的 PNG 壳图。"); return;
        }
        [self editPNG:png config:cfg name:name identifier:nil];
    };
    if (picker.presentingViewController) [picker dismissViewControllerAnimated:YES completion:open];
    else dispatch_async(dispatch_get_main_queue(),open);
}
- (void)tableView:(UITableView *)table accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)path {
    if (!path.section || !path.row) return;
    NSDictionary *item=self.items[path.row-1];
    NSURL *dir=STFrameFolder(item[@"id"]);
    [self editPNG:STReadFile([dir URLByAppendingPathComponent:@"frame.png"],ST_PNG_LIMIT)
           config:STReadFile([dir URLByAppendingPathComponent:@"frame.cfg"],16384)
             name:item[@"name"] identifier:item[@"id"]];
}
- (void)editPNG:(NSData *)png config:(NSData *)cfg name:(NSString *)name identifier:(NSString *)uid {
    UIImage *image=STReadPNG(png,0);
    if(!image) { STAlert(self,@"无法读取 PNG。请选择单帧壳图，最长边 8192 像素，最多 1600 万像素。"); return; }
    CGFloat w=image.size.width,h=image.size.height;
    STQuad quad={{{w*0.1,h*0.08},{w*0.9,h*0.08},{w*0.9,h*0.92},{w*0.1,h*0.92}}};
    BOOL valid=!cfg || STParseCFG(cfg.bytes,cfg.length,w,h,&quad);
    STFrameEditor *editor=[STFrameEditor new];
    editor.png=png; editor.pixels=image.size; editor.frameName=name; editor.initial=quad;
    __weak typeof(self) weakSelf=self;
    editor.completion=^(NSString *label, NSData *output) {
        [weakSelf storePNG:png config:output name:label replacing:uid];
    };
    if (valid) { [self.navigationController pushViewController:editor animated:YES]; return; }
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"CFG 格式不匹配或坐标越界" message:@"支持 tl、tr、br、bl 四点像素坐标，或 x、y、width、height。也可以保留 PNG 重新定位，不会更改源文件。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"手动定位" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self.navigationController pushViewController:editor animated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)storePNG:(NSData *)png config:(NSData *)cfg name:(NSString *)name replacing:(NSString *)old {
    NSString *uid=NSUUID.UUID.UUIDString;
    NSURL *dir=STFrameFolder(uid);
    NSFileManager *fm=NSFileManager.defaultManager;
    BOOL ok=[fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil] &&
        [png writeToURL:[dir URLByAppendingPathComponent:@"frame.png"] atomically:YES] &&
        [cfg writeToURL:[dir URLByAppendingPathComponent:@"frame.cfg"] atomically:YES] &&
        [name writeToURL:[dir URLByAppendingPathComponent:@"name.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (!ok) {
        [fm removeItemAtURL:dir error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{ STAlert(self.navigationController.topViewController,@"保存失败，请检查存储空间和素材目录权限。"); });
        return;
    }
    [self.navigationController popToViewController:self animated:YES];
    [self.items insertObject:@{@"id":uid,@"name":name} atIndex:0];
    if (![self choose:uid]) { [self.tableView reloadData]; return; }
    if (old) {
        for (NSDictionary *item in self.items.copy) if ([old isEqual:item[@"id"]]) {
            [self.items removeObject:item];
            [fm removeItemAtURL:STFrameFolder(old) error:nil];
        }
    }
    [self.tableView reloadData];
}
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return path.section==1 && path.row>0;
}
- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (style!=UITableViewCellEditingStyleDelete || !path.section || !path.row) return;
    NSDictionary *item=self.items[path.row-1];
    NSString *uid=item[@"id"];
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"删除这套素材？" message:@"只删除插件内的副本，原始文件不受影响。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){
        if ([self.selection isEqual:uid] && ![self choose:nil]) return;
        if ([NSFileManager.defaultManager removeItemAtURL:STFrameFolder(uid) error:nil]) {
            [self.items removeObject:item]; [table reloadData];
        } else STAlert(self,@"无法删除本地副本。");
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
