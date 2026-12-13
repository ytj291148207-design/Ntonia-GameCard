#import "../STFrame.h"
#import "../FrameDocument.h"

@interface STFrameLibraryController : UITableViewController
@end

@interface STFrameEditor : UIViewController
@property(nonatomic,copy) NSString *frameName;
@property(nonatomic,copy) NSString *author;
@property(nonatomic,strong) NSData *png;
@property(nonatomic) CGSize pixels;
@property(nonatomic) STQuad initial;
@property(nonatomic,copy) void (^completion)(NSString *name, NSData *cfg);
@end

static inline void STAlert(UIViewController *vc, NSString *text) {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"套壳素材" message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}
