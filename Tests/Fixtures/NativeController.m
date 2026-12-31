// Foreground iOS fixture converted by the launcher. Only the virtual controller
// created by this test gets a handler. Physical controllers are counted only.
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

static UIWindow *window;
static GCVirtualController *pad;
static NSMutableDictionary *results;
static int connections, disconnections;
static BOOL receivedInput;

static void sample(NSString *stage) {
    int extended = 0, xbox = 0;
    NSArray<GCController *> *devices = GCController.controllers;
    for (GCController *device in devices) {
        if (device.extendedGamepad) ++extended;
        if ([device.extendedGamepad isKindOfClass:GCXboxGamepad.class]) ++xbox;
    }
    results[stage] = @{ @"devices": @(devices.count), @"extended": @(extended), @"xbox": @(xbox),
                        @"connections": @(connections), @"disconnections": @(disconnections) };
}

static void finish(void) {
    sample(@"end");
    results[@"input"] = @(receivedInput);
    NSString *home = NSProcessInfo.processInfo.environment[@"mhy_GAME_DATA"];
    [results writeToFile:[home stringByAppendingPathComponent:@"controllers.plist"] atomically:YES];
    exit(0);
}

static void connectPad(void) {
    sample(@"cold");
    // Model a game resetting the +load setting before the next attachment.
    GCController.shouldMonitorBackgroundEvents = NO;
    GCVirtualControllerConfiguration *config = [GCVirtualControllerConfiguration new];
    config.elements = [NSSet setWithObjects:GCInputButtonA, GCInputButtonB, GCInputLeftThumbstick, nil];
    pad = [GCVirtualController virtualControllerWithConfiguration:config];
    [pad connectWithReplyHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || !pad.controller.extendedGamepad) { finish(); return; }
            sample(@"hot");
            results[@"monitoring"] = @(GCController.shouldMonitorBackgroundEvents);
            pad.controller.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad *profile, GCControllerElement *element) {
                if (element == profile.buttonA && profile.buttonA.pressed) receivedInput = YES;
            };
            if (@available(iOS 17.0, *)) [pad setValue:1 forButtonElement:GCInputButtonA];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [pad disconnect];
            });
        });
    }];
}

@interface Delegate : UIResponder <UIApplicationDelegate> @end
@implementation Delegate @end
@interface SceneDelegate : UIResponder <UIWindowSceneDelegate> @end
@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    window.rootViewController = [UIViewController new];
    [window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        results[@"foreground"] = @(window.isKeyWindow && scene.activationState == UISceneActivationStateForegroundActive);
        connectPad();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(); });
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        results = [NSMutableDictionary dictionary];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) { ++connections; }];
        [center addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
            ++disconnections;
            if (results[@"hot"]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ finish(); });
            }
        }];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(Delegate.class));
    }
}
