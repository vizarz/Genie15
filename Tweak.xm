#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <math.h>
#import "GNClosingProbe.h"

#import "GNIconPreview.h"
#import "GNNativeMesh.h"
#import "GNSystemAnimator.h"

#define GN_VERSION "0.3.0~dev5"

#define GN_MAX_TAP_DURATION 0.45
#define GN_MAX_TAP_MOVEMENT 14.0

#pragma mark - SpringBoard interfaces

@interface SBHomeScreenViewController : UIViewController
@end

@interface SBFluidSwitcherItemContainer : UIView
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