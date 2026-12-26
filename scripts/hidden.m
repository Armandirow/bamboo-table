// Loaded into a test copy of the app by run-hidden.sh: its windows exist and take events, but are never seen,
// and it neither shows in the Dock nor comes to the front.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static IMP replace(Class type, SEL name, id block) {
    return method_setImplementation(class_getInstanceMethod(type, name), imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void hide(void) {
    SEL alpha = @selector(setAlphaValue:), make = @selector(initWithContentRect:styleMask:backing:defer:);
    __block IMP setAlpha = NULL, init = NULL;
    setAlpha = replace(NSWindow.class, alpha, ^(NSWindow *window, CGFloat value) {
        ((void (*)(id, SEL, CGFloat))setAlpha)(window, alpha, 0);
    });
    init = replace(NSWindow.class, make, ^id(NSWindow *window, NSRect frame, NSUInteger style, NSUInteger backing, BOOL defer) {
        window = ((id (*)(id, SEL, NSRect, NSUInteger, NSUInteger, BOOL))init)(window, make, frame, style, backing, defer);
        window.alphaValue = 0;
        window.ignoresMouseEvents = YES;
        return window;
    });
    SEL policy = @selector(setActivationPolicy:);
    __block IMP setPolicy = NULL;
    setPolicy = replace(NSApplication.class, policy, ^BOOL(NSApplication *app, NSInteger value) {
        return ((BOOL (*)(id, SEL, NSInteger))setPolicy)(app, policy, NSApplicationActivationPolicyAccessory);
    });
    replace(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(NSApplication *app, BOOL others) {});
    replace(NSApplication.class, @selector(activate), ^(NSApplication *app) {});
}
