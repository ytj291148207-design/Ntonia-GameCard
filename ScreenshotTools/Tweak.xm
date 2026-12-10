static BOOL STIsScreenshotEditor(UIViewController *controller) {
    if (!controller) return NO;
    Class target=NSClassFromString(@"SSSScreenshotsViewController");
    if (target && [controller isKindOfClass:target]) return YES;
    return [controller respondsToSelector:NSSelectorFromString(@"visibleScreenshots")] &&
           [controller respondsToSelector:NSSelectorFromString(@"currentScreenshot")];
}
