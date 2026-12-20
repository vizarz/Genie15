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

static unsigned long GNInjectionAtomicIncrement(unsigned long *counter) {

    return __atomic_add_fetch(
        counter,
        1UL,
        __ATOMIC_RELAXED
    );
}

static unsigned long GNInjectionAtomicLoad(unsigned long *counter) {

    return __atomic_load_n(
        counter,
        __ATOMIC_RELAXED
    );
}

extern "C" void GNReportInjectionStatus(
    CALayer *layer,
    const char *mode
) {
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
        GNInjectionAtomicLoad(&GNInjectionTotalCalls),
        GNInjectionAtomicLoad(&GNInjectionMainCalls),
        GNInjectionAtomicLoad(&GNInjectionBackgroundCalls),
        GNInjectionAtomicLoad(&GNInjectionNilKeyCalls),
        GNInjectionAtomicLoad(&GNInjectionAcceptedCalls),
        GNInjectionAtomicLoad(&GNInjectionExceptions)
    );
}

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
#pragma mark - Animation Injection Probe

#define GN_INJECTION_ENABLED 1
#define GN_INJECTION_MAX_EVENTS 120
#define GN_INJECTION_MAX_DEPTH 3
#define GN_INJECTION_MAX_CHILDREN 12

#define GN_INJECT_LOG(...) \
    os_log(OS_LOG_DEFAULT, "[Genie15] INJECT " __VA_ARGS__)

static NSUInteger GNInjectionEventCount = 0;

static void GNReportInjectedAnimation(
    CAAnimation *animation,
    NSString *key,
    CALayer *layer,
    NSUInteger eventID,
    NSUInteger depth
) {
    if (!animation || !layer) {
        return;
    }

    if (depth > GN_INJECTION_MAX_DEPTH) {
        return;
    }

    NSString *animationClass =
        NSStringFromClass([animation class]);

    NSString *keyPath = @"none";

    if ([animation isKindOfClass:[CAPropertyAnimation class]]) {
        CAPropertyAnimation *propertyAnimation =
            (CAPropertyAnimation *)animation;

        keyPath = propertyAnimation.keyPath ?: @"nil";
    }

    NSString *owner = @"none";

    if (layer.delegate) {
        owner = NSStringFromClass([layer.delegate class]);
    }

    GN_INJECT_LOG(
        "ANIM | id=%lu | layer=%{public}p | owner=%{public}@ "
        "| key=%{public}@ | class=%{public}@ | path=%{public}@ "
        "| duration=%.6f | speed=%.4f | begin=%.6f "
        "| offset=%.6f | depth=%lu",
        (unsigned long)eventID,
        (__bridge void *)layer,
        owner,
        key ?: @"<nil>",
        animationClass,
        keyPath,
        animation.duration,
        animation.speed,
        animation.beginTime,
        animation.timeOffset,
        (unsigned long)depth
    );

    // Исследование пружинных анимаций.

    if ([animation isKindOfClass:[CASpringAnimation class]]) {
        CASpringAnimation *spring =
            (CASpringAnimation *)animation;

        GN_INJECT_LOG(
            "SPRING | id=%lu | mass=%.5f "
            "| stiffness=%.5f | damping=%.5f "
            "| initialVelocity=%.5f | settling=%.6f",
            (unsigned long)eventID,
            spring.mass,
            spring.stiffness,
            spring.damping,
            spring.initialVelocity,
            spring.settlingDuration
        );
    }

    // Исследование стандартных анимаций.

    if ([animation isKindOfClass:[CABasicAnimation class]]) {
        CABasicAnimation *basic =
            (CABasicAnimation *)animation;

        GN_INJECT_LOG(
            "BASIC | id=%lu | path=%{public}@ "
            "| hasFrom=%d | hasTo=%d | hasBy=%d "
            "| additive=%d | cumulative=%d",
            (unsigned long)eventID,
            keyPath,
            basic.fromValue != nil,
            basic.toValue != nil,
            basic.byValue != nil,
            basic.additive,
            basic.cumulative
        );
    }

    // Исследование покадровых анимаций.

    if ([animation isKindOfClass:[CAKeyframeAnimation class]]) {
        CAKeyframeAnimation *keyframe =
            (CAKeyframeAnimation *)animation;

        GN_INJECT_LOG(
            "KEYFRAME | id=%lu | values=%lu "
            "| keyTimes=%lu | mode=%{public}@",
            (unsigned long)eventID,
            (unsigned long)keyframe.values.count,
            (unsigned long)keyframe.keyTimes.count,
            keyframe.calculationMode ?: @"none"
        );
    }

    // Исследование групп анимаций.

    if ([animation isKindOfClass:[CAAnimationGroup class]]) {
        CAAnimationGroup *group =
            (CAAnimationGroup *)animation;

        NSArray *children = group.animations;

        GN_INJECT_LOG(
            "GROUP | id=%lu | count=%lu "
            "| duration=%.6f | depth=%lu",
            (unsigned long)eventID,
            (unsigned long)children.count,
            group.duration,
            (unsigned long)depth
        );

        if (depth >= GN_INJECTION_MAX_DEPTH) {
            return;
        }

        NSUInteger limit = MIN(
            children.count,
            (NSUInteger)GN_INJECTION_MAX_CHILDREN
        );

        for (NSUInteger index = 0; index < limit; index++) {
            CAAnimation *child = children[index];

            if (![child isKindOfClass:[CAAnimation class]]) {
                continue;
            }

            NSString *childKey = [
                NSString stringWithFormat:@"%@[%lu]",
                key ?: @"<nil>",
                (unsigned long)index
            ];

            GNReportInjectedAnimation(
                child,
                childKey,
                layer,
                eventID,
                depth + 1
            );
        }
    }
}

static void GNObserveAnimationInjection(
    CALayer *layer,
    CAAnimation *animation,
    NSString *key
) {
    // Count every intercepted call atomically before any diagnostic filter.
    BOOL onMainThread = [NSThread isMainThread];

    GNInjectionAtomicIncrement(&GNInjectionTotalCalls);

    if (onMainThread) {
        GNInjectionAtomicIncrement(&GNInjectionMainCalls);
    } else {
        GNInjectionAtomicIncrement(&GNInjectionBackgroundCalls);
    }

    if (!key) {
        GNInjectionAtomicIncrement(&GNInjectionNilKeyCalls);
    }

    BOOL isGenieAnimation =
        [key hasPrefix:@"com.genie15."];

    if (!isGenieAnimation) {
        GNInjectionAtomicIncrement(&GNInjectionAcceptedCalls);
    }

    if (!GN_INJECTION_ENABLED ||
        !layer ||
        !animation ||
        !onMainThread ||
        isGenieAnimation) {
        return;
    }

    // Ограничиваем количество диагностических событий.

    if (GNInjectionEventCount >= GN_INJECTION_MAX_EVENTS) {
        return;
    }

    GNInjectionEventCount++;

    NSUInteger eventID = GNInjectionEventCount;

    CFTimeInterval now = CACurrentMediaTime();

    CATransform3D transform = layer.transform;
    CGPoint position = layer.position;
    CGRect bounds = layer.bounds;

    GN_INJECT_LOG(
        "ADD | id=%lu | time=%.6f | layer=%{public}p "
        "| class=%{public}@ | key=%{public}@",
        (unsigned long)eventID,
        now,
        (__bridge void *)layer,
        NSStringFromClass([layer class]),
        key ?: @"<nil>"
    );

    GN_INJECT_LOG(
        "GEOMETRY | id=%lu | scale=(%.5f,%.5f) "
        "| position=(%.2f,%.2f) "
        "| bounds=(%.2f,%.2f) "
        "| layerSpeed=%.4f",
        (unsigned long)eventID,
        transform.m11,
        transform.m22,
        position.x,
        position.y,
        bounds.size.width,
        bounds.size.height,
        layer.speed
    );

    GNReportInjectedAnimation(
        animation,
        key,
        layer,
        eventID,
        0
    );

    if (GNInjectionEventCount == GN_INJECTION_MAX_EVENTS) {
        GN_INJECT_LOG(
            "LIMIT REACHED | events=%lu",
            (unsigned long)GNInjectionEventCount
        );
    }
}

%group GNAnimationInjectionProbe

%hook SBFluidSwitcherItemContainerLayer

- (void)addAnimation:(CAAnimation *)animation
              forKey:(NSString *)key {

    @try {
        GNObserveAnimationInjection(
            (CALayer *)self,
            animation,
            key
        );
    }
    @catch (NSException *exception) {
        GNInjectionAtomicIncrement(&GNInjectionExceptions);

        GN_INJECT_LOG(
            "EXCEPTION | name=%{public}@ | reason=%{public}@",
            exception.name,
            exception.reason
        );
    }

    // Передаём системную анимацию без изменений.

    %orig(animation, key);
}

%end

%end
%ctor {

    @autoreleasepool {
        GNInjectionLayerClass = NSClassFromString(
            @"SBFluidSwitcherItemContainerLayer"
        );

        GNInjectionClassFound =
            GNInjectionLayerClass &&
            [GNInjectionLayerClass isSubclassOfClass:[CALayer class]];

        GNInjectionMethodFound =
            GNInjectionClassFound &&
            class_getInstanceMethod(
                GNInjectionLayerClass,
                @selector(addAnimation:forKey:)
            ) != NULL;

        if (
            GN_INJECTION_ENABLED &&
            GNInjectionClassFound &&
            GNInjectionMethodFound
        ) {
            %init(GNAnimationInjectionProbe);

            GNInjectionInitCompleted = YES;

            GN_INJECT_LOG(
                "HOOK INITIALIZED | class=%{public}@ | methodFound=%d | initCompleted=%d",
                NSStringFromClass(GNInjectionLayerClass),
                (int)GNInjectionMethodFound,
                (int)GNInjectionInitCompleted
            );
        } else {
            GN_INJECT_LOG(
                "HOOK UNAVAILABLE | classFound=%d | methodFound=%d",
                (int)GNInjectionClassFound,
                (int)GNInjectionMethodFound
            );
        }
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