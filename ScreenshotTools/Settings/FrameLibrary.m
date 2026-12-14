#import "STFrameUI.h"
#import "FrameZip.h"
#import "../STShared.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface STZipSetPicker : UITableViewController
@property(nonatomic,strong) NSData *catalogData;
@property(nonatomic,copy) void (^selectionHandler)(STZipPair pair);
@property(nonatomic,copy) dispatch_block_t cancelHandler;
@end
@implementation STZipSetPicker
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"选择套壳";
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.tableView.rowHeight=56;
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:^{ if (self.cancelHandler) self.cancelHandler(); }];
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    (void)section; return ((STZipCatalog *)self.catalogData.bytes)->count;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuse=@"FrameZipChoice";
    UITableViewCell *cell=[table dequeueReusableCellWithIdentifier:reuse];
    if (!cell) cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
    STZipCatalog *catalog=(STZipCatalog *)self.catalogData.bytes;
    STZipPair pair=catalog->pairs[indexPath.row];
    cell.textLabel.text=[NSString stringWithUTF8String:pair.title]?:@"自定义套壳";
    cell.detailTextLabel.text=@"PNG + CFG";
    cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [table deselectRowAtIndexPath:indexPath animated:YES];
    STZipCatalog *catalog=(STZipCatalog *)self.catalogData.bytes;
    STZipPair pair=catalog->pairs[indexPath.row];
    [self dismissViewControllerAnimated:YES completion:^{ if (self.selectionHandler) self.selectionHandler(pair); }];
}
@end

@interface STFrameLibraryController () <UIDocumentPickerDelegate>
@property(nonatomic,strong) NSMutableArray<NSDictionary *> *items;
@property(nonatomic,copy) NSString *selection;
@property(nonatomic) NSInteger importMode;
@property(nonatomic,strong) NSURL *archiveURL;
@property(nonatomic) BOOL archiveScopeActive;
@property(nonatomic,strong) NSMutableArray<NSURL *> *scopedInputURLs;
@end

@implementation STFrameLibraryController
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"套壳选择";
    self.tableView.rowHeight=60;
    self.items=[NSMutableArray array];
    self.scopedInputURLs=[NSMutableArray array];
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
    return section ? @"升级后请重新点选一次，显示蓝色勾即已保存。点右侧 ⓘ 重新定位或导出 CFG。左滑可删除本地副本。" : @"可直接选 ZIP，无需解压。多套素材请将每套 PNG 和 CFG 设为同名。也可同时选择两个文件，或只选 PNG 手动定位。";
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
        BOOL on=item?[self.selection isEqual:item[@"id"]]:[self.selection isEqual:ST_BUILTIN_ID];
        c.text=item?item[@"name"]:@"内置深色手机壳";
        c.image=[UIImage systemImageNamed:on?@"checkmark.circle.fill":@"circle"];
        c.imageProperties.tintColor=on?UIColor.systemBlueColor:UIColor.tertiaryLabelColor;
        if (on) cell.accessibilityTraits|=UIAccessibilityTraitSelected;
        if (item) cell.accessoryType=UITableViewCellAccessoryDetailButton;
    }
    cell.contentConfiguration=c; return cell;
}
- (void)choose:(NSString *)uid completion:(dispatch_block_t)completion {
    [self setReading:YES];
    self.navigationItem.hidesBackButton=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            NSError *error=nil;
            BOOL ok=STSetSelectedFrame(uid,&error);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setReading:NO];
                self.navigationItem.hidesBackButton=NO;
                self.selection=STSelectedFrame();
                if (ok && [self.selection isEqual:uid]) {
                    if (completion) completion();
                    STPost(ST_CHANGED);
                } else STAlert(self,error.localizedDescription?:@"无法确认当前套壳，请重新选择。");
                [self.tableView reloadData];
            });
        }
    });
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section) { [self choose:path.row?self.items[path.row-1][@"id"]:ST_BUILTIN_ID completion:nil]; return; }
    self.importMode=path.row;
    UTType *kind=path.row==0?UTTypePNG:(path.row==2?UTTypeZIP:UTTypeData);
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[kind] asCopy:NO];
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
- (NSData *)copyScopedFile:(NSURL *)url limit:(NSUInteger)limit error:(NSError **)error {
    if (![self.scopedInputURLs containsObject:url]) {
        BOOL scoped=[url startAccessingSecurityScopedResource];
        if (scoped) [self.scopedInputURLs addObject:url];
    }
    __block NSData *data=nil;
    NSError *coordinateError=nil;
    NSFileCoordinator *coordinator=[[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&coordinateError byAccessor:^(NSURL *readURL){
        data=STReadFile(readURL,limit);
    }];
    if (!data && error) {
        NSString *reason=coordinateError.localizedDescription?:@"请检查文件大小、下载状态和访问权限。";
        *error=[NSError errorWithDomain:@"ScreenshotTools.Import" code:2 userInfo:@{NSLocalizedDescriptionKey:[@"读取素材失败：" stringByAppendingString:reason]}];
    }
    return data;
}
- (void)releaseInputURLs {
    for (NSURL *url in self.scopedInputURLs) [url stopAccessingSecurityScopedResource];
    [self.scopedInputURLs removeAllObjects];
}
- (void)releaseArchive {
    if (self.archiveScopeActive) [self.archiveURL stopAccessingSecurityScopedResource];
    self.archiveScopeActive=NO; self.archiveURL=nil;
}
- (void)zipError:(STZipResult)result {
    NSString *text=@"ZIP 已损坏、内容为空或压缩方式不受支持。请使用普通 ZIP。";
    switch (result) {
        case STZipLimit: text=@"ZIP 可达 8 GiB，最多 65,536 项、4,096 套。每张 PNG ≤ 24 MiB，每份 CFG ≤ 16 KiB。"; break;
        case STZipNoPair: text=@"ZIP 里没找到配套的 PNG 和 CFG。请检查同一套素材的文件名是否一致。"; break;
        case STZipLocked: text=@"请先去掉 ZIP 密码再导入。"; break;
        case STZipAmbiguous: text=@"多套素材无法按同名配对，请确保每个 .png 与对应 .cfg 文件名相同。"; break;
        default: break;
    }
    STAlert(self,text);
}
- (STZipResult)coordinateArchiveRead:(NSURL *)url operation:(STZipResult (^)(NSURL *))operation {
    __block STZipResult result=STZipInvalid;
    NSError *error=nil;
    NSFileCoordinator *coordinator=[[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&error byAccessor:^(NSURL *readURL){
        result=operation(readURL);
    }];
    return error?STZipInvalid:result;
}
- (void)extractPair:(STZipPair)pair {
    NSURL *url=self.archiveURL;
    if (!url) { [self zipError:STZipInvalid]; return; }
    [self setReading:YES];
    NSString *name=[NSString stringWithUTF8String:pair.title].lastPathComponent?:@"自定义套壳";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            __block STZipContent files={0};
            STZipResult result=[self coordinateArchiveRead:url operation:^STZipResult(NSURL *readURL){
                return STZipExtractFile(readURL.fileSystemRepresentation,pair,&files);
            }];
            NSData *png=nil,*cfg=nil;
            if (result==STZipOK) {
                png=[NSData dataWithBytesNoCopy:files.png length:files.pngLength freeWhenDone:YES];
                cfg=[NSData dataWithBytesNoCopy:files.cfg length:files.cfgLength freeWhenDone:YES];
            }
            dispatch_async(dispatch_get_main_queue(),^{
                [self setReading:NO]; [self releaseArchive];
                if (self.navigationController.topViewController!=self) return;
                if (result!=STZipOK) { [self zipError:result]; return; }
                [self editPNG:png config:cfg name:name identifier:nil];
            });
        }
    });
}
- (void)choosePair:(NSData *)data {
    STZipCatalog *catalog=(STZipCatalog *)data.bytes;
    if (!catalog || !catalog->count) { [self releaseArchive]; [self zipError:STZipNoPair]; return; }
    if (catalog->count==1) { [self extractPair:catalog->pairs[0]]; return; }
    STZipSetPicker *picker=[STZipSetPicker new];
    picker.catalogData=data;
    __weak typeof(self) weakSelf=self;
    picker.selectionHandler=^(STZipPair pair){ [weakSelf extractPair:pair]; };
    picker.cancelHandler=^{ [weakSelf releaseArchive]; };
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:picker] animated:YES completion:nil];
}
- (void)importArchive:(NSURL *)url {
    // Keep the security scope obtained synchronously in didPickDocumentsAtURLs.
    if (![url isEqual:self.archiveURL]) {
        [self releaseArchive];
        self.archiveURL=url;
        self.archiveScopeActive=[url startAccessingSecurityScopedResource];
    } else if (!self.archiveScopeActive) {
        self.archiveScopeActive=[url startAccessingSecurityScopedResource];
    }
    [self setReading:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @autoreleasepool {
            NSMutableData *catalog=[NSMutableData dataWithLength:sizeof(STZipCatalog)];
            STZipResult result=[self coordinateArchiveRead:url operation:^STZipResult(NSURL *readURL){
                return STZipListFile(readURL.fileSystemRepresentation,catalog.mutableBytes);
            }];
            NSData *snapshot=result==STZipOK?[catalog copy]:nil;
            dispatch_async(dispatch_get_main_queue(),^{
                [self setReading:NO];
                if (self.navigationController.topViewController!=self) { [self releaseArchive]; return; }
                if (result!=STZipOK) { [self releaseArchive]; [self zipError:result]; return; }
                [self choosePair:snapshot];
            });
        }
    });
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSInteger mode=self.importMode;
    NSURL *pickedZip=(urls.count==1 && (mode==2 || [urls.firstObject.pathExtension.lowercaseString isEqual:@"zip"]))?urls.firstObject:nil;
    [self releaseInputURLs];
    if (pickedZip) {
        [self releaseArchive];
        self.archiveURL=pickedZip;
        self.archiveScopeActive=[pickedZip startAccessingSecurityScopedResource];
    } else {
        for (NSURL *url in urls) if ([url startAccessingSecurityScopedResource]) [self.scopedInputURLs addObject:url];
    }
    void (^open)(void)=^{
        if (pickedZip) { [self importArchive:pickedZip]; return; }
        if (mode==2 || urls.count!=(mode==1?2:1)) {
            [self releaseInputURLs];
            STAlert(self,@"请选择一个 ZIP，或同时选一张 PNG 和一份 CFG。"); return;
        }
        NSData *png=nil,*cfg=nil; NSString *name=nil; NSError *readError=nil;
        for (NSURL *url in urls) {
            NSString *ext=url.pathExtension.lowercaseString;
            if ([ext isEqual:@"png"]) {
                png=[self copyScopedFile:url limit:ST_PNG_LIMIT error:&readError];
                name=url.lastPathComponent.stringByDeletingPathExtension;
            } else if ([ext isEqual:@"cfg"]) cfg=[self copyScopedFile:url limit:ST_CFG_LIMIT error:&readError];
        }
        [self releaseInputURLs];
        if (!png || (mode==1 && !cfg)) {
            NSString *msg=readError.localizedDescription;
            if (!msg) msg=mode==1?@"请同时选中一张 PNG 和一份 CFG。":@"请选一张不超过 24 MiB 的 PNG 壳图。";
            STAlert(self,msg); return;
        }
        [self editPNG:png config:cfg name:name identifier:nil];
    };
    if (picker.presentingViewController) [picker dismissViewControllerAnimated:YES completion:open];
    else dispatch_async(dispatch_get_main_queue(),open);
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    [self releaseArchive];
    [self releaseInputURLs];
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
    [self.tableView reloadData];
    [self choose:uid completion:^{
        if (old) {
            for (NSDictionary *item in self.items.copy) if ([old isEqual:item[@"id"]] &&
                [fm removeItemAtURL:STFrameFolder(old) error:nil]) [self.items removeObject:item];
        }
    }];
}
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return path.section==1 && path.row>0;
}
- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (style!=UITableViewCellEditingStyleDelete || !path.section || !path.row) return;
    NSDictionary *item=self.items[path.row-1];
    NSString *uid=item[@"id"];
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"删除这套素材？" message:[self.selection isEqual:uid]?@"将删除插件内的副本并切换至内置壳，原文件不受影响。":@"只删除插件内的副本，原始文件不受影响。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){
        dispatch_block_t remove=^{
            if ([NSFileManager.defaultManager removeItemAtURL:STFrameFolder(uid) error:nil]) {
                [self.items removeObject:item]; [table reloadData];
            } else STAlert(self,@"无法删除本地副本。");
        };
        if ([self.selection isEqual:uid]) [self choose:ST_BUILTIN_ID completion:remove];
        else remove();
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
