#pragma once
#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <ControlCenterUIKit/CCUIButtonModuleView.h>

// Minimal declarations verified against public RuntimeBrowser headers and the
// local CCPerspective static reconstruction. Never reimplement its material.
@interface CCUIButtonModuleViewController : UIViewController <CCUIContentModuleContentViewController>
@property (nonatomic, readonly) CCUIButtonModuleView *buttonView;
@property (nonatomic, getter=isSelected) BOOL selected;
@property (nonatomic, strong) UIImage *glyphImage;
@property (nonatomic, strong) UIImage *selectedGlyphImage;
@property (nonatomic, strong) UIColor *glyphColor;
@property (nonatomic, strong) UIColor *selectedGlyphColor;
- (void)buttonTapped:(id)button forEvent:(UIEvent *)event;
- (void)willTransitionToExpandedContentMode:(BOOL)expanded;
- (void)didTransitionToExpandedContentMode:(BOOL)expanded;
@end
