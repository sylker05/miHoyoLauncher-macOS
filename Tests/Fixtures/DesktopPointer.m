// Linked only into the isolated Catalyst host. Exercise the game's preference,
// not the OS's decision to grant a pointer lock on the test machine.
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>

@interface IOSViewController : UIViewController
@property(nonatomic) BOOL wantsLock;
@property(nonatomic) NSUInteger refreshes;
@end

@implementation IOSViewController
- (BOOL)prefersPointerLocked { return self.wantsLock; }
- (void)setNeedsUpdateOfPrefersPointerLocked { self.refreshes++; }
@end

void checkDesktopPointer(UIWindowScene *scene, BOOL desktop, NSString *output) {
    IOSViewController *controller = [IOSViewController new];
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
    window.rootViewController = controller;
    window.alpha = 0;
    [window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 3), dispatch_get_main_queue(), ^{
        NSMutableString *errors = [NSMutableString string];
        if (!window.isKeyWindow || scene.activationState != UISceneActivationStateForegroundActive)
            [errors appendString:@"fixture not active "];
        controller.wantsLock = YES;
        if (controller.prefersPointerLocked != desktop) [errors appendString:@"lock request "];
        controller.wantsLock = NO;
        if (controller.prefersPointerLocked) [errors appendString:@"forced lock "];

        // No mouse press, movement, or real system-wide focus change. The app
        // can receive multiple notifications for one return to the same window.
        controller.refreshes = 0;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center postNotificationName:UIApplicationDidBecomeActiveNotification object:UIApplication.sharedApplication];
        [center postNotificationName:UISceneDidActivateNotification object:scene];
        [center postNotificationName:UIWindowDidBecomeKeyNotification object:window];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (controller.refreshes != (desktop ? 1 : 0)) [errors appendString:@"focus refresh "];
            // Simulate pointer re-entry with no new focus notification. Only
            // exercise our own recognizer, never move the system cursor.
            controller.refreshes = 0;
            NSUInteger observers = 0;
            for (UIGestureRecognizer *gesture in window.gestureRecognizers) {
                if (![gesture isKindOfClass:UIHoverGestureRecognizer.class] ||
                    ![NSStringFromClass(gesture.delegate.class) hasSuffix:@".DesktopPointer"]) continue;
                observers++;
                if (gesture.cancelsTouchesInView) [errors appendString:@"consumes touches "];
                gesture.state = UIGestureRecognizerStateBegan;
            }
            if (observers != (desktop ? 1 : 0)) [errors appendString:@"hover observers "];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
                if (controller.refreshes != (desktop ? 1 : 0)) [errors appendString:@"hover refresh "];
                [(errors.length ? errors : @"ok") writeToFile:output atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            });
        });
    });
}
