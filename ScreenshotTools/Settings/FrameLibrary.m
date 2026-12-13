#import "STFrameUI.h"
#import "FrameZip.h"
#import "../STShared.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface STFrameLibraryController () <UIDocumentPickerDelegate>
@property(nonatomic,strong) NSMutableArray<NSDictionary *> *items;
@property(nonatomic,copy) NSString *selection;
@property(nonatomic) NSInteger importMode;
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
    return section ? self.items.count+1 : 3;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    return section ? @"我的套壳" : @"添加素材";
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    return section ? @"点名称切换素材，点右侧 ⓘ 重新定位或导出 CFG。左滑可删除本地副本。" : @"可直接选 ZIP，无需解压。多套素材请将每套 PNG 和 CFG 设为同名。也可同时选择两个文件，或只选 PNG 手动定位。";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *c=cell.defaultContentConfiguration;
    if (!path.section) {
        c.text=(@[@"只选 PNG，生成 CFG",@"导入 PNG + CFG",@"导入 ZIP 素材包"])[path.row];
        c.image=[UIImage systemImageNamed:(@[@"viewfinder",@"folder.badge.plus",@"doc.zipper"])[path.row]];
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
    self.importMode=path.row;
    UTType *kind=path.row==0?UTTypePNG:(path.row==2?UTTypeZIP:UTTypeData);
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[kind] asCopy:YES];
    picker.delegate=self; picker.allowsMultipleSelection=path.row==1;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)setReading:(BOOL)reading {
    self.tableView.userInteractionEnabled=!reading;
    if (!reading) { self.navigationItem.rightBarButtonItem=nil; return; }
    UIActivityIndicatorView *v=[[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [v startAnimating];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithCustomView:v];
}
- (void)zipError:(STZipResult)result {
    NSString *text=@"ZIP 已损坏、内容为空或压缩方式不受支持。请使用普通 ZIP。";
    switch (result) {
        case STZipLimit: text=@"ZIP 最多 96 MiB、256 项、64 套。单张 PNG 最多 24 MiB，CFG 最多 16 KiB。"; break;
        case STZipNoPair: text=@"ZIP 里没找到配套的 PNG 和 CFG。请检查是否还有一层压缩包。"; break;
        case STZipLocked: text=@"请先去掉 ZIP 密码再导入。"; break;
        case STZipAmbiguous: text=@"ZIP 内有多个文件，无法确定配对。请将每套 PNG 和 CFG 设为同名，例如 8.png 和 8.cfg。"; break;
        default: break;
    }
    STAlert(self,text);
}
- (void)extractPair:(STZipPair)pair fromZip:(NSData *)zip {
    [self setReading:YES];
    NSString *name=[NSString stringWithUTF8String:pair.title].lastPathComponent?:@"自定义套壳";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            STZipContent files={0};
            STZipResult result=STZipExtract(zip.bytes,zip.length,pair,&files);
            NSData *png=nil, *cfg=nil;
            if (result==STZipOK) {
                png=[NSData dataWithBytesNoCopy:files.png length:files.pngLength freeWhenDone:YES];
                cfg=[NSData dataWithBytesNoCopy:files.cfg length:files.cfgLength freeWhenDone:YES];
            }
            dispatch_async(dispatch_get_main_queue(),^{
                [self setReading:NO];
                if (self.navigationController.topViewController!=self) return;
                if (result!=STZipOK) { [self zipError:result]; return; }
                [self editPNG:png config:cfg name:name identifier:nil];
            });
        }
    });
}
- (void)choosePair:(const STZipCatalog *)list fromZip:(NSData *)zip {
    if (list->count==1) { [self extractPair:list->pairs[0] fromZip:zip]; return; }
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"选择一套素材" message:@"已按 PNG 和 CFG 文件名配对。" preferredStyle:UIAlertControllerStyleAlert];
    for (size_t i=0;i<list->count;i++) {
        STZipPair pair=list->pairs[i];
        NSString *label=[NSString stringWithUTF8String:pair.title]?:[NSString stringWithFormat:@"素材 %zu",i+1];
        [a addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
            [self extractPair:pair fromZip:zip];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)importArchive:(NSURL *)url {
    [self setReading:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            NSNumber *length=nil;
            [url getResourceValue:&length forKey:NSURLFileSizeKey error:nil];
            NSData *zip=length && length.unsignedLongLongValue<=ST_ZIP_LIMIT ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil] : nil;
            NSMutableData *catalog=[NSMutableData dataWithLength:sizeof(STZipCatalog)];
            STZipResult result=length.unsignedLongLongValue>ST_ZIP_LIMIT ? STZipLimit : STZipList(zip.bytes,zip.length,catalog.mutableBytes);
            dispatch_async(dispatch_get_main_queue(),^{
                [self setReading:NO];
                if (self.navigationController.topViewController!=self) return;
                if (result!=STZipOK) { [self zipError:result]; return; }
                [self choosePair:catalog.bytes fromZip:zip];
            });
        }
    });
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSInteger mode=self.importMode;
    void (^open)(void)=^{
        if (urls.count==1 && (mode==2 || [urls.firstObject.pathExtension.lowercaseString isEqual:@"zip"])) {
            [self importArchive:urls.firstObject]; return;
        }
        if (mode==2 || urls.count!=(mode==1?2:1)) {
            STAlert(self,@"请选择一个 ZIP，或同时选一张 PNG 和一份 CFG。"); return;
        }
        NSData *png=nil,*cfg=nil; NSString *name=nil;
        for (NSURL *url in urls) {
            NSString *ext=url.pathExtension.lowercaseString;
            if ([ext isEqual:@"png"]) {
                png=STReadFile(url,ST_PNG_LIMIT); name=url.lastPathComponent.stringByDeletingPathExtension;
            } else if ([ext isEqual:@"cfg"]) cfg=STReadFile(url,ST_CFG_LIMIT);
        }
        if (!png || (mode==1 && !cfg)) {
            STAlert(self,mode==1?@"请同时选中一张 PNG 和一份 CFG。PNG ≤ 24 MiB，CFG ≤ 16 KiB。":@"请选一张不超过 24 MiB 的 PNG 壳图。"); return;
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
    NSDictionary *metadata=nil; NSString *reason=nil;
    BOOL valid=!cfg || STDecodeConfig(cfg,w,h,&quad,&metadata,&reason);
    if (!uid && [metadata[@"name"] isKindOfClass:NSString.class] && [metadata[@"name"] length] && [metadata[@"name"] length]<=64)
        name=metadata[@"name"];
    STFrameEditor *editor=[STFrameEditor new];
    editor.png=png; editor.pixels=image.size; editor.frameName=name; editor.initial=quad;
    if ([metadata[@"author"] isKindOfClass:NSString.class] && [metadata[@"author"] length]<=512)
        editor.author=metadata[@"author"];
    __weak typeof(self) weakSelf=self;
    editor.completion=^(NSString *label, NSData *output) {
        [weakSelf storePNG:png config:output name:label replacing:uid];
    };
    if (valid) { [self.navigationController pushViewController:editor animated:YES]; return; }
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"无法使用这份 CFG" message:[reason stringByAppendingString:@" 也可以保留 PNG 手动定位，不会改动原始文件。"] preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"手动定位" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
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
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){
        if ([self.selection isEqual:uid] && ![self choose:nil]) return;
        if ([NSFileManager.defaultManager removeItemAtURL:STFrameFolder(uid) error:nil]) {
            [self.items removeObject:item]; [table reloadData];
        } else STAlert(self,@"无法删除本地副本。");
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
