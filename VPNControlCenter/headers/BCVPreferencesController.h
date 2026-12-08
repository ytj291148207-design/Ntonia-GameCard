#pragma once
#import <UIKit/UIKit.h>

// Prefer the real private headers when supplied by Theos. This fallback declares
// only the inheritance/host API; it deliberately declares no private ivars.
#if __has_include(<Preferences/PSListController.h>)
#import <Preferences/PSListController.h>
#else
@class PSSpecifier;
@interface PSViewController : UIViewController
- (instancetype)initForContentSize:(CGSize)contentSize;
@property (nonatomic, strong) PSSpecifier *specifier;
@property (nonatomic, strong) PSViewController *parentController;
@property (nonatomic, strong) PSViewController *rootController;
@end

@interface PSListController : PSViewController <UITableViewDataSource, UITableViewDelegate>
@end
#endif
