// Standalone PlayTools: prepare native input profiles, not controller-to-touch mappings.
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <stdarg.h>
#import <sys/time.h>
#import <execinfo.h>

extern void _dispatch_main_queue_callback_4CF(void *);

__attribute__((visibility("hidden")))
@interface BackgroundControllerLoader : NSObject
@end

@implementation BackgroundControllerLoader

static int report = NOTIFY_TOKEN_INVALID;
static NSString *channel;
static NSUInteger initial, connections, disconnections, activations;
static void trace(const char *fmt, ...) {
    FILE *file = fopen("/tmp/mhy_pt_trace.log", "a");
    if (!file) return;
    struct timeval tv;
    gettimeofday(&tv, NULL);
    fprintf(file, "%ld.%03d ", (long)tv.tv_sec, (int)(tv.tv_usec / 1000));
    va_list args;
    va_start(args, fmt);
    vfprintf(file, fmt, args);
    va_end(args);
    fputc('\n', file);
    fclose(file);
}

static IMP originalControllersIMP;
static IMP originalCurrentIMP;
static NSArray *currentDevices(void) {
    if (originalControllersIMP)
        return ((NSArray *(*)(id, SEL))originalControllersIMP)(GCController.class, sel_registerName("controllers"));
    return GCController.controllers;
}
static NSArray *loggedControllers(id self, SEL _cmd) {
    static int calls;
    NSArray *result = ((NSArray *(*)(id, SEL))originalControllersIMP)(self, _cmd);
    if (calls < 30) {
        ++calls;
        trace("GAME +controllers #%d count=%lu", calls, (unsigned long)result.count);
        if (calls <= 3) {
            void *frames[16];
            int n = backtrace(frames, 16);
            for (int i = 0; i < n; ++i) {
                Dl_info info;
                if (dladdr(frames[i], &info) && info.dli_fname) {
                    const char *base = strrchr(info.dli_fname, '/');
                    trace("  frame%d %s+0x%lx", i, base ? base + 1 : info.dli_fname,
                          (unsigned long)((char *)frames[i] - (char *)info.dli_fbase));
                }
            }
        }
    }
    return result;
}
static id loggedCurrent(id self, SEL _cmd) {
    static int calls;
    id result = ((id (*)(id, SEL))originalCurrentIMP)(self, _cmd);
    if (calls < 30) { ++calls; trace("GAME +current #%d ptr=%p", calls, result); }
    return result;
}

// Genshin's Unity/Rewired layer enumerates GameController only while the engine
// starts. GameController's Bluetooth service replies asynchronously, so a pad
// that is already connected can still be missing at that moment. Wait only when
// a HID gamepad is physically attached so controller-less launches pay no cost.
static BOOL hasAttachedHIDGamepad(void) {
    typedef unsigned int mhy_io_t;
    static CFMutableDictionaryRef (*serviceMatching)(const char *);
    static int (*getMatchingServices)(unsigned int, CFDictionaryRef, mhy_io_t *);
    static mhy_io_t (*iteratorNext)(mhy_io_t);
    static int (*objectRelease)(mhy_io_t);
    static CFTypeRef (*createProperty)(mhy_io_t, CFStringRef, CFAllocatorRef, unsigned int);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
        if (!iokit) return;
        serviceMatching = dlsym(iokit, "IOServiceMatching");
        getMatchingServices = dlsym(iokit, "IOServiceGetMatchingServices");
        iteratorNext = dlsym(iokit, "IOIteratorNext");
        objectRelease = dlsym(iokit, "IOObjectRelease");
        createProperty = dlsym(iokit, "IORegistryEntryCreateCFProperty");
    });
    if (!serviceMatching || !getMatchingServices || !iteratorNext || !objectRelease || !createProperty) return NO;
    CFMutableDictionaryRef query = serviceMatching("IOHIDDevice");
    if (!query) return NO;
    mhy_io_t iterator = 0;
    // IOServiceGetMatchingServices consumes the matching dictionary.
    int kr = getMatchingServices(0, query, &iterator);
    if (kr != 0) return NO;
    BOOL found = NO;
    mhy_io_t service;
    while ((service = iteratorNext(iterator))) {
        int page = 0, usage = 0;
        CFTypeRef pageRef = createProperty(service, CFSTR("PrimaryUsagePage"), kCFAllocatorDefault, 0);
        CFTypeRef usageRef = createProperty(service, CFSTR("PrimaryUsage"), kCFAllocatorDefault, 0);
        if (pageRef && CFGetTypeID(pageRef) == CFNumberGetTypeID())
            CFNumberGetValue((CFNumberRef)pageRef, kCFNumberIntType, &page);
        if (usageRef && CFGetTypeID(usageRef) == CFNumberGetTypeID())
            CFNumberGetValue((CFNumberRef)usageRef, kCFNumberIntType, &usage);
        if (pageRef) CFRelease(pageRef);
        if (usageRef) CFRelease(usageRef);
        objectRelease(service);
        if (page == 0x01 && (usage == 4 || usage == 5 || usage == 8)) { found = YES; break; }
    }
    objectRelease(iterator);
    return found;
}

+ (void)waitForAttachedGamepad {
    if (!hasAttachedHIDGamepad()) return;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.5];
    while (currentDevices().count == 0 && deadline.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
            _dispatch_main_queue_callback_4CF(NULL);
        }
    }
}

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
    NSArray<GCController *> *devices = currentDevices();
    NSUInteger extended = 0;
    for (GCController *device in devices) {
        GCExtendedGamepad *pad = device.extendedGamepad;
        if (!pad) continue;
        ++extended;
        if (device.playerIndex == GCControllerPlayerIndexUnset) device.playerIndex = GCControllerPlayerIndex1;
        // PlayCover's transparent adapter normally keeps the native input stream
        // running without consuming events. Without any valueChangedHandler,
        // GameController can list a pad while games that only poll profile values
        // (Genshin's Unity/Rewired) never receive an active input stream. Install
        // a no-op only when the game has not set one; games can replace it freely.
        if (pad.valueChangedHandler == nil) {
            pad.valueChangedHandler = ^(GCExtendedGamepad *profile, GCControllerElement *element) {};
        }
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
        double now = NSDate.date.timeIntervalSince1970;
        trace("+load t=%.3f active=%ld", now, (long)UIApplication.sharedApplication.applicationState);
        GCController.shouldMonitorBackgroundEvents = YES;
        [self refresh:nil];

        // Register after the first GameController access so its own activation
        // observer is already in place when the scene becomes active.
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSString *name in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification,
                                 UIApplicationDidBecomeActiveNotification]) {
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                trace("notification %s count=%lu", note.name.UTF8String, (unsigned long)currentDevices().count);
                [self refresh:note];
            }];
        }

        // TEMP diagnostic: Unity's iOS input backend can initialize after the
        // system's early GameController connect notification. Replay it a few
        // times once the app is active and log whatever the game queries.
        static BOOL scheduledInit;
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (scheduledInit) return;
            scheduledInit = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                uintptr_t base = 0;
                for (uint32_t i = 0; i < _dyld_image_count(); i++) {
                    const char *name = _dyld_get_image_name(i);
                    if (name && strstr(name, "/Yuanshen")) {
                        base = (uintptr_t)_dyld_get_image_header(i);
                        break;
                    }
                }
                trace("main base=%p gated=%d", (void *)base,
                      base ? *(int *)(base + 0x15e74420) : -1);
                if (base) {
                    void (*initJoystick)(void) = (void (*)(void))(base + 0x75a4);
                    trace("calling Unity joystick init");
                    initJoystick();
                    trace("returned from Unity joystick init gated=%d classslot=%p",
                          *(int *)(base + 0x15e74420), *(void **)(base + 0x15ddf118));
                    *(void **)(base + 0x15ddf118) = (__bridge void *)[GCController class];
                    trace("filled GCController class slot with %p", *(void **)(base + 0x15ddf118));
                    initJoystick();
                    trace("second Unity joystick init returned gated=%d classslot=%p",
                          *(int *)(base + 0x15e74420), *(void **)(base + 0x15ddf118));
                }
            });
        }];

        static BOOL scheduledReplay;
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (scheduledReplay) return;
            scheduledReplay = YES;
            for (double delay : (double[]){8, 20, 40, 70}) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSArray *devs = currentDevices();
                    trace("replay connect delay=%.0f count=%lu", delay, (unsigned long)devs.count);
                    if (devs.count > 0) {
                        [NSNotificationCenter.defaultCenter postNotificationName:GCControllerDidConnectNotification object:devs.firstObject];
                    }
                });
            }
        }];

        Method controllersMethod = class_getClassMethod(GCController.class, sel_registerName("controllers"));
        if (controllersMethod) {
            originalControllersIMP = method_getImplementation(controllersMethod);
            method_setImplementation(controllersMethod, (IMP)loggedControllers);
        }
        Method currentMethod = class_getClassMethod(GCController.class, sel_registerName("current"));
        if (currentMethod) {
            originalCurrentIMP = method_getImplementation(currentMethod);
            method_setImplementation(currentMethod, (IMP)loggedCurrent);
        }
        trace("+load done");
    }
}
@end
