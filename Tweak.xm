#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <math.h>
#import "GNClosingProbe.h"

#import "GNIconPreview.h"
#import "GNNativeMesh.h"
#import "GNSystemAnimator.h"

#define GN_VERSION "0.4.0~dev3"

#define GN_MAX_TAP_DURATION 0.45
#define GN_MAX_TAP_MOVEMENT 14.0

#define GN_INJECTION_ENABLED 1
#define GN_INJECTION_MAX_EVENTS 120

static Class GNInjectionLayerClass = Nil;
static BOOL GNInjectionClassFound = NO;
static BOOL GNInjectionMethodFound = NO;
static BOOL GNInjectionInitCompleted = NO;

static unsigned long GNInjectionTotalCalls = 0;
static unsigned long GNInjectionMainCalls = 0;
static unsigned long GNInjectionBackgroundCalls = 0;
static unsigned long GNInjectionNilKeyCalls = 0;
static unsigned long GNInjectionAcceptedCalls = 0;
static unsigned long GNInjectionExceptions = 0;

static unsigned long GNInjectionIncrement(unsigned long *counter) {

    return __atomic_add_fetch(
        counter,
        1UL,
        __ATOMIC_RELAXED
    );
}

static unsigned long GNInjectionLoad(unsigned long *counter) {

    return __atomic_load_n(
        counter,
        __ATOMIC_RELAXED
    );
}

static void GNRecordAnimationInjection(
    CALayer *layer,
    CAAnimation *animation,
    NSString *key
);

extern "C" void GNReportInjectionStatus(
    CALayer *layer,
    const char *mode
);

#pragma mark - SpringBoard interfaces

@interface SBHomeScreenViewController : UIViewController
@end

@interface SBFluidSwitcherItemContainer : UIView
@end

@interface SBFluidSwitcherItemContainerLayer : CALayer
@end

#pragma mark - Automatic icon detection

static Class GNIconViewClass = Nil;

static BOOL GNHomeScreenVisible = NO;

static __weak UITouch *GNTrackedTouch = nil;
static __weak UIView *GNTrackedIcon = nil;
static __weak UIWindow *GNTrackedWindow = nil;

static CGPoint GNInitialTouchPoint = {0.0, 0.0};

static NSTimeInterval GNInitialTouchTime = 0.0;

#pragma mark - Touch tracking

static void GNResetTouchTracking(void) {

    GNTrackedTouch = nil;
    GNTrackedIcon = nil;
    GNTrackedWindow = nil;

    GNInitialTouchPoint = CGPointZero;
    GNInitialTouchTime = 0.0;
}

static UIView *GNFindIconView(UIView *view) {

    if (!view || !GNIconViewClass) {
        return nil;
    }

    UIView *current = view;

    NSUInteger depth = 0;

    while (current && depth < 32) {

        if ([current isKindOfClass:GNIconViewClass]) {
            return current;
        }

        current = current.superview;

        depth++;
    }

    return nil;
}

static CGFloat GNTouchDistance(CGPoint a, CGPoint b) {

    return hypot(
        a.x - b.x,
        a.y - b.y
    );
}

static void GNProcessTouchEvent(
    UIWindow *window,
    UIEvent *event
) {

    if (!GNHomeScreenVisible) {
        return;
    }

    if (!window || !event) {
        return;
    }

    if (!GNIconViewClass) {
        return;
    }

    if (event.type != UIEventTypeTouches) {
        return;
    }

    if (window.hidden || window.alpha < 0.1) {
        return;
    }

    NSSet<UITouch *> *touches =
        [event touchesForWindow:window];

    if (touches.count == 0) {
        return;
    }

    // Ignore multi-touch gestures.

    if (touches.count != 1 ||
        event.allTouches.count > 1) {

        GNResetTouchTracking();

        return;
    }

    UITouch *touch = touches.anyObject;

    if (!touch) {
        return;
    }

    if (touch.type != UITouchTypeDirect) {
        return;
    }

    switch (touch.phase) {

        case UITouchPhaseBegan: {

            GNResetTouchTracking();

            UIView *icon = GNFindIconView(touch.view);

            if (!icon) {
                return;
            }

            if (!icon.window ||
                icon.window != window ||
                icon.hidden ||
                icon.alpha < 0.1) {

                return;
            }

            GNTrackedTouch = touch;

            GNTrackedIcon = icon;

            GNTrackedWindow = window;

            GNInitialTouchPoint =
                [touch locationInView:window];

            GNInitialTouchTime = touch.timestamp;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] AUTO touch began | class=%{public}@",
                NSStringFromClass([icon class])
            );

            break;
        }

        case UITouchPhaseMoved: {

            if (touch != GNTrackedTouch ||
                window != GNTrackedWindow) {

                return;
            }

            CGPoint currentPoint =
                [touch locationInView:window];

            CGFloat distance = GNTouchDistance(
                GNInitialTouchPoint,
                currentPoint
            );

            if (distance > GN_MAX_TAP_MOVEMENT) {

                GNResetTouchTracking();
            }

            break;
        }

        case UITouchPhaseEnded: {

            if (touch != GNTrackedTouch ||
                window != GNTrackedWindow) {

                return;
            }

            UIView *icon = GNTrackedIcon;

            NSTimeInterval duration =
                touch.timestamp - GNInitialTouchTime;

            CGPoint finalPoint =
                [touch locationInView:window];

            CGFloat distance = GNTouchDistance(
                GNInitialTouchPoint,
                finalPoint
            );

            GNResetTouchTracking();

            if (!icon || !icon.window) {
                return;
            }

            if (icon.window != window) {
                return;
            }

            if (duration < 0.0 ||
                duration > GN_MAX_TAP_DURATION) {

                return;
            }

            if (distance > GN_MAX_TAP_MOVEMENT) {
                return;
            }

            CGPoint pointInIcon =
                [icon convertPoint:finalPoint
                          fromView:window];

            CGRect expandedBounds =
                CGRectInset(icon.bounds, -6.0, -6.0);

            if (!CGRectContainsPoint(
                    expandedBounds,
                    pointInIcon
                )) {

                return;
            }

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] AUTO tap accepted | duration=%.3f | movement=%.1f",
                duration,
                (double)distance
            );

            [[GNIconPreview sharedInstance]
                handleAutomaticIconTap:icon];

            break;
        }

        case UITouchPhaseCancelled: {

            if (touch == GNTrackedTouch) {

                GNResetTouchTracking();
            }

            break;
        }

        default:
            break;
    }
}

#pragma mark - Animation injection diagnostics

static void GNRecordAnimationInjection(
    CALayer *layer,
    CAAnimation *animation,
    NSString *key
) {
#if GN_INJECTION_ENABLED
    BOOL onMainThread = [NSThread isMainThread];

    unsigned long eventNumber =
        GNInjectionIncrement(&GNInjectionTotalCalls);

    if (onMainThread) {
        GNInjectionIncrement(&GNInjectionMainCalls);
    } else {
        GNInjectionIncrement(&GNInjectionBackgroundCalls);
    }

    if (!key) {
        GNInjectionIncrement(&GNInjectionNilKeyCalls);
    }

    BOOL isGenieAnimation =
        [key hasPrefix:@"com.genie15."];

    if (isGenieAnimation) {
        return;
    }

    GNInjectionIncrement(&GNInjectionAcceptedCalls);

    // Read animation/layer details only on the main thread. The method hook
    // itself may be reached on a background thread, where we only update
    // atomic counters and leave the system call untouched.
    if (!onMainThread ||
        eventNumber > GN_INJECTION_MAX_EVENTS) {
        return;
    }

    @try {
        NSString *animationClass = animation
            ? NSStringFromClass(animation.class)
            : @"nil";

        NSString *keyPath = @"none";

        if ([animation isKindOfClass:
                [CAPropertyAnimation class]]) {
            keyPath =
                ((CAPropertyAnimation *)animation).keyPath ?: @"none";
        }

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] INJECT ANIM | event=%lu | layer=%{public}@ | "
            "animation=%{public}@ | key=%{public}@ | path=%{public}@ | "
            "duration=%.5f | speed=%.4f | begin=%.5f | offset=%.5f",
            eventNumber,
            NSStringFromClass(layer.class),
            animationClass,
            key ?: @"<nil>",
            keyPath,
            animation ? (double)animation.duration : 0.0,
            animation ? (double)animation.speed : 0.0,
            animation ? (double)animation.beginTime : 0.0,
            animation ? (double)animation.timeOffset : 0.0
        );
    } @catch (NSException *exception) {
        GNInjectionIncrement(&GNInjectionExceptions);

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] INJECT DIAGNOSTIC EXCEPTION | %{public}@",
            exception.reason ?: @"unknown"
        );
    }
#endif
}

extern "C" void GNReportInjectionStatus(
    CALayer *layer,
    const char *mode
) {
#if GN_INJECTION_ENABLED
    BOOL correctLayer =
        layer &&
        GNInjectionLayerClass &&
        [layer isKindOfClass:GNInjectionLayerClass];

    BOOL responds =
        layer &&
        [layer respondsToSelector:
            @selector(addAnimation:forKey:)];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] VERIFY STATUS | mode=%{public}s | "
        "classFound=%d | methodFound=%d | initCompleted=%d | "
        "correctLayer=%d | responds=%d | actualClass=%{public}@",
        mode ?: "UNKNOWN",
        (int)GNInjectionClassFound,
        (int)GNInjectionMethodFound,
        (int)GNInjectionInitCompleted,
        (int)correctLayer,
        (int)responds,
        layer ? NSStringFromClass(layer.class) : @"none"
    );

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] VERIFY COUNTERS | mode=%{public}s | "
        "total=%lu | main=%lu | background=%lu | nilKeys=%lu | "
        "accepted=%lu | exceptions=%lu",
        mode ?: "UNKNOWN",
        GNInjectionLoad(&GNInjectionTotalCalls),
        GNInjectionLoad(&GNInjectionMainCalls),
        GNInjectionLoad(&GNInjectionBackgroundCalls),
        GNInjectionLoad(&GNInjectionNilKeyCalls),
        GNInjectionLoad(&GNInjectionAcceptedCalls),
        GNInjectionLoad(&GNInjectionExceptions)
    );
#endif
}

#pragma mark - Animation injection hook

%group GNAnimationInjectionProbe

%hook SBFluidSwitcherItemContainerLayer

- (void)addAnimation:(CAAnimation *)animation
              forKey:(NSString *)key {

    GNRecordAnimationInjection(self, animation, key);

    // Diagnostics are observational: always pass the original arguments to
    // SpringBoard exactly once, without modifying the animation.
    %orig(animation, key);
}

%end

%end

#pragma mark - Home screen hooks

%group GNHomeScreen

%hook SBHomeScreenViewController

- (void)viewWillAppear:(BOOL)animated {

    %orig;

    [[GNClosingProbe sharedInstance]
        homeWillAppear];
}

- (void)viewDidAppear:(BOOL)animated {

    %orig;

    if (!self.isViewLoaded) {
        return;
    }

    GNHomeScreenVisible = YES;

    [[GNIconPreview sharedInstance]
        prepareAutomaticModeInView:self.view];

    [[GNClosingProbe sharedInstance]
        homeDidAppear];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] AUTO home screen visible"
    );
}

- (void)viewWillDisappear:(BOOL)animated {

    %orig;

    [[GNClosingProbe sharedInstance]
        homeWillDisappear];
}

- (void)viewDidDisappear:(BOOL)animated {

    %orig;

    GNHomeScreenVisible = NO;

    GNResetTouchTracking();

    [GNNativeMesh stopDemo];

    [[GNClosingProbe sharedInstance]
        homeDidDisappear];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] AUTO home screen hidden"
    );
}

%end

%end
#pragma mark - Window event observation

%group GNWindowEvents

%hook UIWindow

- (void)sendEvent:(UIEvent *)event {

    if (GNHomeScreenVisible &&
        GNIconViewClass &&
        event.type == UIEventTypeTouches) {

        @try {

            GNProcessTouchEvent(self, event);

        } @catch (NSException *exception) {

            GNResetTouchTracking();

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] AUTO touch exception: %{public}@",
                exception.reason
            );
        }
    }

    %orig(event);
}

%end

%end

#pragma mark - Application container hooks

%group GNApplicationContainer

%hook SBFluidSwitcherItemContainer

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        [[GNSystemAnimator sharedInstance]
            registerContainer:self];

        [[GNClosingProbe sharedInstance]
            registerContainer:self];

    } else {

        [[GNSystemAnimator sharedInstance]
            unregisterContainer:self];

        [[GNClosingProbe sharedInstance]
            unregisterContainer:self];
    }
}

%end

%end
#pragma mark - Initialization

%ctor {

    @autoreleasepool {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] v" GN_VERSION " loaded"
        );

        Class homeClass =
            NSClassFromString(
                @"SBHomeScreenViewController"
            );

        Class containerClass =
            NSClassFromString(
                @"SBFluidSwitcherItemContainer"
            );

        GNIconViewClass =
            NSClassFromString(@"SBIconView");

        BOOL nativeSupported =
            [GNNativeMesh isSupported];

        BOOL homeSupported =
            homeClass &&
            [homeClass isSubclassOfClass:
                [UIViewController class]];

        BOOL containerSupported =
            containerClass &&
            [containerClass isSubclassOfClass:
                [UIView class]];

        BOOL iconSupported =
            GNIconViewClass &&
            [GNIconViewClass isSubclassOfClass:
                [UIView class]];

        GNInjectionLayerClass =
            NSClassFromString(
                @"SBFluidSwitcherItemContainerLayer"
            );

        GNInjectionClassFound =
            GNInjectionLayerClass &&
            [GNInjectionLayerClass isSubclassOfClass:
                [CALayer class]];

        SEL injectionSelector =
            @selector(addAnimation:forKey:);

        GNInjectionMethodFound =
            GNInjectionClassFound &&
            class_getInstanceMethod(
                GNInjectionLayerClass,
                injectionSelector
            ) != NULL;

        if (GN_INJECTION_ENABLED &&
            GNInjectionClassFound &&
            GNInjectionMethodFound) {

            %init(GNAnimationInjectionProbe);

            GNInjectionInitCompleted = YES;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] INJECT HOOK INITIALIZED | class=%{public}@ | method=addAnimation:forKey:",
                NSStringFromClass(GNInjectionLayerClass)
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] INJECT HOOK UNAVAILABLE | classFound=%d | methodFound=%d",
                (int)GNInjectionClassFound,
                (int)GNInjectionMethodFound
            );
        }

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native Mesh API: %{public}@",
            nativeSupported ? @"SUPPORTED" : @"UNSUPPORTED"
        );

        if (homeSupported) {

            %init(GNHomeScreen);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home screen initialized"
            );
        }

        if (nativeSupported &&
            containerSupported) {

            %init(GNApplicationContainer);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SYSTEM container integration enabled"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SYSTEM integration unavailable"
            );
        }

        if (nativeSupported &&
            homeSupported &&
            containerSupported &&
            iconSupported) {

            %init(GNWindowEvents);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] AUTO application opening enabled"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] AUTO unavailable | home=%d | container=%d | icon=%d",
                (int)homeSupported,
                (int)containerSupported,
                (int)iconSupported
            );
        }
    }
}