// Standalone PlayTools: prepare native input profiles, not controller-to-touch mappings.
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <notify.h>

__attribute__((visibility("hidden")))
@interface BackgroundControllerLoader : NSObject
@end

@implementation BackgroundControllerLoader

static int report = NOTIFY_TOKEN_INVALID;
static NSString *channel;
static NSUInteger initial, connections, disconnections, activations;

+ (void)refresh:(NSNotification *)note {
    if ([note.name isEqual:GCControllerDidConnectNotification]) {
        ++connections;
        // As in upstream ControlMode, restore the launch policy on connection.
        // Leave the game's valueChangedHandler, player index and queue alone.
        if (!GCController.shouldMonitorBackgroundEvents) GCController.shouldMonitorBackgroundEvents = YES;
    } else if ([note.name isEqual:GCControllerDidDisconnectNotification]) {
        ++disconnections;
    } else if (note) {
        ++activations;
    }

    // current may be nil until input arrives. Resolve all native profiles, even
    // for a pad paired before startup or while another window had focus.
    NSArray<GCController *> *devices = GCController.controllers;
    NSUInteger extended = 0;
    for (GCController *device in devices) {
        if (device.extendedGamepad) ++extended;
    }
    if (!note) initial = devices.count;
    if (report == NOTIFY_TOKEN_INVALID) return;

    // mhyControllerSession: version followed by six saturating one-byte counts.
    // The full snapshot survives coalesced wakeups; no device or input data.
    uint64_t state = 1;
    NSUInteger counts[] = {initial, devices.count, extended, connections, disconnections, activations};
    for (size_t i = 0; i < sizeof(counts) / sizeof(counts[0]); ++i) {
        state = (state << 8) | MIN(counts[i], 255);
    }
    if (notify_set_state(report, state) == NOTIFY_STATUS_OK) notify_post(channel.UTF8String);
}

+ (void)load {
    @autoreleasepool {
        NSString *launch = NSProcessInfo.processInfo.environment[@"MHY_CONTROLLER_SESSION"];
        NSUUID *session = launch ? [[NSUUID alloc] initWithUUIDString:launch] : nil;
        if (session) {
            channel = [@"mhy.controller." stringByAppendingString:session.UUIDString];
            if (notify_register_check(channel.UTF8String, &report) != NOTIFY_STATUS_OK) report = NOTIFY_TOKEN_INVALID;
        }
        // Subscribe before the first (often empty) enumeration, independently
        // of the desktop plugin and before the host's main function.
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSString *name in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification,
                                 UIApplicationDidBecomeActiveNotification]) {
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [self refresh:note];
            }];
        }
        GCController.shouldMonitorBackgroundEvents = YES;
        [self refresh:nil];
    }
}
@end
