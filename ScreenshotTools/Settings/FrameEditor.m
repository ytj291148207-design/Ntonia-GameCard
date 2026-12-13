#import "STFrameUI.h"

@interface STFrameEditor ()
@property(nonatomic,strong) UIImageView *canvas;
@property(nonatomic,strong) UIImage *shell;
@property(nonatomic,strong) CAShapeLayer *guide;
@property(nonatomic,strong) NSMutableArray<UIButton *> *dots;
@property(nonatomic,strong) UILabel *details;
@property(nonatomic,strong) UIStackView *footer;
@property(nonatomic,strong) UIButton *previewButton;
@property(nonatomic) STQuad quad;
@property(nonatomic) NSInteger selected;
@property(nonatomic) BOOL previewing;
@property(nonatomic) STPixel origin;
@end

@implementation STFrameEditor
- (UIButton *)control:(NSString *)title action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.adjustsFontSizeToFitWidth=YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"四点定位";
    self.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(saveFrame)];
    self.quad=self.initial;
    self.shell=STReadPNG(self.png,1400);
    self.canvas=[[UIImageView alloc] initWithImage:self.shell];
    self.canvas.backgroundColor=[UIColor colorWithWhite:0.66 alpha:0.24];
    [self.view addSubview:self.canvas];
    self.guide=[CAShapeLayer layer];
    self.guide.strokeColor=UIColor.systemBlueColor.CGColor;
    self.guide.fillColor=[UIColor.systemBlueColor colorWithAlphaComponent:0.1].CGColor;
    self.guide.lineWidth=1.5;
    self.guide.lineDashPattern=@[@5,@3];
    [self.canvas.layer addSublayer:self.guide];
    self.dots=[NSMutableArray array];
    for(int i=0;i<4;i++) {
        UIButton *p=[self control:[@(i+1) stringValue] action:@selector(selectPoint:)];
        p.tag=i; p.bounds=CGRectMake(0,0,44,44);
        p.titleLabel.font=[UIFont boldSystemFontOfSize:13];
        [p setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        p.accessibilityLabel=(@[@"左上角",@"右上角",@"右下角",@"左下角"])[i];
        CALayer *disk=[CALayer layer]; disk.frame=CGRectMake(9,9,26,26);
        disk.cornerRadius=13; disk.borderWidth=2; disk.borderColor=UIColor.whiteColor.CGColor;
        [p.layer insertSublayer:disk atIndex:0];
        [p addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
        [self.dots addObject:p]; [self.view addSubview:p];
    }
    self.details=[UILabel new]; self.details.textAlignment=NSTextAlignmentCenter;
    self.details.numberOfLines=2;
    self.details.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    self.details.adjustsFontSizeToFitWidth=YES;
    UIStackView *arrows=[UIStackView new]; arrows.distribution=UIStackViewDistributionFillEqually;
    for (int i=0;i<4;i++) {
        UIButton *b=[self control:(@[@"← 1",@"↑ 1",@"↓ 1",@"→ 1"])[i] action:@selector(nudge:)];
        b.tag=i; [arrows addArrangedSubview:b];
    }
    self.previewButton=[self control:@"预览效果" action:@selector(togglePreview)];
    UIStackView *tools=[[UIStackView alloc] initWithArrangedSubviews:@[[self control:@"重置" action:@selector(reset)],self.previewButton,[self control:@"导出 CFG" action:@selector(exportCFG)]]];
    tools.distribution=UIStackViewDistributionFillEqually;
    self.footer=[[UIStackView alloc] initWithArrangedSubviews:@[self.details,arrows,tools]];
    self.footer.axis=UILayoutConstraintAxisVertical;
    self.footer.distribution=UIStackViewDistributionFillEqually;
    self.footer.backgroundColor=UIColor.secondarySystemGroupedBackgroundColor;
    self.footer.layer.cornerRadius=15;
    [self.view addSubview:self.footer];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect safe=UIEdgeInsetsInsetRect(self.view.bounds,self.view.safeAreaInsets);
    CGFloat height=MIN(138,safe.size.height*0.39);
    self.footer.frame=CGRectMake(safe.origin.x+12,CGRectGetMaxY(safe)-height-4,safe.size.width-24,height);
    safe.size.height-=height+6;
    CGFloat scale=MAX(0.001,MIN((safe.size.width-56)/self.pixels.width,(safe.size.height-50)/self.pixels.height));
    CGFloat w=self.pixels.width*scale,h=self.pixels.height*scale;
    self.canvas.frame=CGRectMake(CGRectGetMidX(safe)-w/2,CGRectGetMidY(safe)-h/2,w,h);
    [self redraw];
}
- (void)redraw {
    STQuad q=self.quad;
    BOOL valid=STValidQuad(q,self.pixels.width,self.pixels.height);
    self.navigationItem.rightBarButtonItem.enabled=valid;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    UIBezierPath *path=[UIBezierPath bezierPath];
    for (int i=0;i<4;i++) {
        UIButton *p=self.dots[i];
        p.hidden=self.previewing;
        p.layer.sublayers.firstObject.backgroundColor=(self.selected==i ? UIColor.systemOrangeColor : UIColor.systemBlueColor).CGColor;
        CGPoint local=CGPointMake(q.p[i].x*self.canvas.bounds.size.width/self.pixels.width,
                                  q.p[i].y*self.canvas.bounds.size.height/self.pixels.height);
        p.center=[self.canvas convertPoint:local toView:self.view];
        if (i) [path addLineToPoint:local]; else [path moveToPoint:local];
    }
    [path closePath]; self.guide.path=path.CGPath;
    self.guide.strokeColor=(valid?UIColor.systemBlueColor:UIColor.systemRedColor).CGColor;
    self.guide.hidden=self.previewing;
    [CATransaction commit];
    STPixel point=q.p[self.selected];
    self.details.text=self.previewing ? @"模拟屏幕 · 检查四边是否露白或被遮挡" :
        [NSString stringWithFormat:@"%@\n%@   X %.1f   Y %.1f",valid?@"拖动圆点对齐屏幕，点箭头微调 1 像素":@"四点须按顺时针排列，不能交叉",self.dots[self.selected].accessibilityLabel,point.x,point.y];
}
- (void)selectPoint:(UIButton *)sender {
    self.selected=sender.tag; [self redraw];
}
- (void)moveTo:(STPixel)point {
    STQuad q=self.quad;
    q.p[self.selected]=(STPixel){round(MAX(0,MIN(point.x,self.pixels.width))),round(MAX(0,MIN(point.y,self.pixels.height)))};
    self.quad=q; [self redraw];
}
- (void)drag:(UIPanGestureRecognizer *)pan {
    if (pan.state==UIGestureRecognizerStateBegan) {
        self.selected=pan.view.tag;
        self.origin=self.quad.p[self.selected];
    }
    CGPoint delta=[pan translationInView:self.view];
    [self moveTo:(STPixel){self.origin.x+delta.x*self.pixels.width/self.canvas.bounds.size.width,
                           self.origin.y+delta.y*self.pixels.height/self.canvas.bounds.size.height}];
}
- (void)nudge:(UIButton *)button {
    if (self.previewing) [self togglePreview];
    STPixel point=self.quad.p[self.selected];
    point.x+=(button.tag==3)-(button.tag==0); point.y+=(button.tag==2)-(button.tag==1);
    [self moveTo:point];
}
- (void)reset {
    if (self.previewing) [self togglePreview];
    self.quad=self.initial; self.selected=0; [self redraw];
}
- (NSData *)config {
    char buf[256];
    if (!STWriteCFG(self.quad,self.pixels.width,self.pixels.height,buf,sizeof(buf))) {
        STAlert(self,@"请按左上、右上、右下、左下顺序放置四点。"); return nil;
    }
    return [NSData dataWithBytes:buf length:strlen(buf)];
}
- (void)togglePreview {
    if (self.previewing) {
        self.canvas.image=self.shell;
    } else {
        if (![self config]) return;
        UIGraphicsImageRendererFormat *fmt=[UIGraphicsImageRendererFormat defaultFormat]; fmt.scale=1;
        UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(390,844) format:fmt];
        UIImage *demo=[renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [[UIColor colorWithRed:0.07 green:0.19 blue:0.41 alpha:1] setFill]; UIRectFill(CGRectMake(0,0,390,844));
            for (int i=0;i<18;i++) {
                [[UIColor colorWithRed:0.12 green:0.66 blue:0.85 alpha:0.10] setFill];
                [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(-190+14*i,340+16*i,750,710)] fill];
            }
            [@"9:41" drawAtPoint:CGPointMake(88,90) withAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor,NSFontAttributeName:[UIFont systemFontOfSize:98 weight:UIFontWeightSemibold]}];
            [UIColor.whiteColor setStroke]; CGContextStrokeRectWithWidth(ctx.CGContext,CGRectMake(4,4,382,836),2);
            [UIColor.whiteColor setFill]; [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(128,824,134,5) cornerRadius:2.5] fill];
        }];
        STQuad q=self.quad;
        for(int i=0;i<4;i++) { q.p[i].x*=self.shell.size.width/self.pixels.width; q.p[i].y*=self.shell.size.height/self.pixels.height; }
        UIImage *result=STComposite(demo,self.shell,q);
        if(!result) { STAlert(self,@"无法合成预览，请检查四角位置或更换 PNG。"); return; }
        self.canvas.image=result;
    }
    self.previewing=!self.previewing;
    [self.previewButton setTitle:self.previewing?@"继续定位":@"预览效果" forState:UIControlStateNormal];
    [self redraw];
}
- (void)exportCFG {
    NSData *legacy=[self config]; if (!legacy) return;
    NSData *json=STEncodeSingle(self.quad,self.pixels.width,self.pixels.height,self.frameName,self.author);
    UIAlertController *choice=[UIAlertController alertControllerWithTitle:@"导出 CFG" message:@"两种格式都可以重新导入。" preferredStyle:UIAlertControllerStyleAlert];
    if (json) [choice addAction:[UIAlertAction actionWithTitle:@"JSON 单屏（single）" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        [self exportData:json];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"旧版四点文本" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        [self exportData:legacy];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:choice animated:YES completion:nil];
}
- (void)exportData:(NSData *)cfg {
    NSURL *temp=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSString *base=[self.frameName.lastPathComponent stringByReplacingOccurrencesOfString:@":" withString:@"_"];
    if(!base.length || base.length>64) base=@"Frame";
    NSURL *url=[temp URLByAppendingPathComponent:[base stringByAppendingPathExtension:@"cfg"]];
    if (![NSFileManager.defaultManager createDirectoryAtURL:temp withIntermediateDirectories:YES attributes:nil error:nil] ||
        ![cfg writeToURL:url atomically:YES]) { STAlert(self,@"无法生成文件，请检查可用空间。"); return; }
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initForExportingURLs:@[url] asCopy:YES];
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)saveFrame {
    NSData *cfg=[self config]; if (!cfg) return;
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"保存并选用" message:@"生成 CFG，原始文件不会被改动。" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f){ f.text=self.frameName; f.placeholder=@"素材名称"; }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert=a;
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        NSString *name=[weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length || name.length>64) name=@"自定义套壳";
        NSData *saved=STEncodeSingle(self.quad,self.pixels.width,self.pixels.height,name,self.author)?:cfg;
        if (self.completion) self.completion(name,saved);
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
