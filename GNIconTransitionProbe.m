#import "GNIconTransitionProbe.h"


#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#pragma mark - Configuration

#define GN_DELAYED_ICON_ENABLED 1
#define GN_FULL_ICON_SUPPRESSION 1

#define GN_ICON_FADE_START 0.50
#define GN_ICON_FADE_END 0.80

#define GN_ICON_OVERRIDE_DURATION 0.085

#define GN_ICON_MAX_SEARCH_DEPTH 8
#define GN_ICON_MAX_SEARCH_LAYERS 96

#define GN_ICON_MAX_GEOMETRY_ERROR 12.0

static NSString * const GNIconAnimationKey =
    @"com.genie15.transition.iconOpacity";

#pragma mark - Interface

@interface GNIconTransitionProbe ()

@property (nonatomic, weak)
    UIView *container;

@property (nonatomic, weak)
    CALayer *overlayLayer;

@property (nonatomic, weak)
    CALayer *accessoryLayer;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    BOOL running;

@property (nonatomic, assign)
    BOOL overlayIdentified;

@property (nonatomic, assign)
    BOOL overrideInstalled;

@property (nonatomic, assign)
    BOOL completed;

@property (nonatomic, assign)
    NSUInteger searchAttempts;

@property (nonatomic, assign)
    NSUInteger updateCount;

@property (nonatomic, assign)
    NSUInteger visitedCount;

@property (nonatomic, assign)
    CGFloat lastOpacity;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@end

@implementation GNIconTransitionProbe

#pragma mark - Singleton

+ (instancetype)sharedInstance {

    static GNIconTransitionProbe *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        instance =
            [[GNIconTransitionProbe alloc] init];
    });

    return instance;
}

#pragma mark - Math

- (CGFloat)clamp:(CGFloat)value {

    return MAX(0.0, MIN(1.0, value));
}

- (CGFloat)smooth:(CGFloat)value {

    CGFloat t = [self clamp:value];

    return t * t * (3.0 - 2.0 * t);
}

- (CGFloat)opacityForMorph:(CGFloat)morph
{
    if (GN_FULL_ICON_SUPPRESSION) {
        return 0.0;
    }

    CGFloat range =
        GN_ICON_FADE_END - GN_ICON_FADE_START;

    if (range <= 0.0) {
        return 1.0;
    }

    CGFloat t =
        (morph - GN_ICON_FADE_START) / range;

    t = MAX(0.0, MIN(1.0, t));

    return t * t * (3.0 - 2.0 * t);
}

#pragma mark - Layer utilities

- (BOOL)layer:(CALayer *)layer
    hasOwnerClass:(NSString *)className {

    if (!layer || !className.length) {
        return NO;
    }

    Class targetClass =
        NSClassFromString(className);

    id owner = layer.delegate;

    if (!targetClass || !owner) {
        return NO;
    }

    return [owner isKindOfClass:targetClass];
}

- (BOOL)layer:(CALayer *)layer
    isDescendantOfLayer:(CALayer *)ancestor {

    if (!layer || !ancestor) {
        return NO;
    }

    CALayer *current = layer;

    NSUInteger depth = 0;

    while (current && depth < 64) {

        if (current == ancestor) {
            return YES;
        }

        current = current.superlayer;

        depth++;
    }

    return NO;
}

#pragma mark - Presentation geometry

- (BOOL)getScreenRect:(CGRect *)result
              forLayer:(CALayer *)layer
                window:(UIWindow *)window {

    if (!result || !layer || !window) {
        return NO;
    }

    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    CALayer *windowPresentation =
        (CALayer *)window.layer.presentationLayer;

    if (!presentation ||
        !windowPresentation) {

        return NO;
    }

    CALayer *current = presentation;

    BOOL sameTree = NO;

    NSUInteger depth = 0;

    while (current && depth < 128) {

        if (current == windowPresentation) {

            sameTree = YES;

            break;
        }

        current = current.superlayer;

        depth++;
    }

    if (!sameTree) {
        return NO;
    }

    CGRect windowRect =
        [presentation convertRect:presentation.bounds
                          toLayer:windowPresentation];

    if (CGRectIsEmpty(windowRect) ||
        CGRectIsNull(windowRect) ||
        CGRectIsInfinite(windowRect)) {

        return NO;
    }

    CGRect screenRect =
        [window convertRect:windowRect
          toCoordinateSpace:
            window.screen.coordinateSpace];

    if (!isfinite(screenRect.origin.x) ||
        !isfinite(screenRect.origin.y) ||
        !isfinite(screenRect.size.width) ||
        !isfinite(screenRect.size.height)) {

        return NO;
    }

    if (CGRectIsEmpty(screenRect) ||
        CGRectIsNull(screenRect) ||
        CGRectIsInfinite(screenRect)) {

        return NO;
    }

    *result = screenRect;

    return YES;
}

- (CGFloat)geometryErrorBetween:(CGRect)first
                           and:(CGRect)second {

    CGFloat dx =
        fabs(CGRectGetMidX(first) -
             CGRectGetMidX(second));

    CGFloat dy =
        fabs(CGRectGetMidY(first) -
             CGRectGetMidY(second));

    CGFloat dw =
        fabs(CGRectGetWidth(first) -
             CGRectGetWidth(second));

    CGFloat dh =
        fabs(CGRectGetHeight(first) -
             CGRectGetHeight(second));

    return MAX(
        MAX(dx, dy),
        MAX(dw, dh)
    );
}

#pragma mark - Overlay search

- (void)collectOverlayLayers:(CALayer *)layer
                       depth:(NSUInteger)depth
                     results:
    (NSMutableArray<CALayer *> *)results {

    if (!layer ||
        depth > GN_ICON_MAX_SEARCH_DEPTH ||
        self.visitedCount >=
            GN_ICON_MAX_SEARCH_LAYERS) {

        return;
    }

    self.visitedCount++;

    if ([self layer:layer
              hasOwnerClass:
                @"SBFluidSwitcherIconOverlayView"]) {

        [results addObject:layer];

        return;
    }

    NSArray<CALayer *> *children =
        [layer.sublayers copy];

    for (CALayer *child in children) {

        if (self.visitedCount >=
            GN_ICON_MAX_SEARCH_LAYERS) {

            break;
        }

        [self collectOverlayLayers:child
                             depth:depth + 1
                           results:results];
    }
}

- (BOOL)findOverlayForContainer:(UIView *)container {

    if (!container || !container.window) {
        return NO;
    }

    CALayer *containerLayer =
        container.layer;

    CALayer *contentLayer =
        containerLayer.superlayer;

    if (!contentLayer) {
        return NO;
    }

    if (![self layer:contentLayer
               hasOwnerClass:
                @"SBFluidSwitcherContentView"]) {

        return NO;
    }

    UIWindow *window = container.window;

    CGRect containerRect = CGRectZero;

    if (![self getScreenRect:&containerRect
                    forLayer:containerLayer
                      window:window]) {

        return NO;
    }

    NSArray<CALayer *> *siblings =
        [contentLayer.sublayers copy];

    self.visitedCount = 0;

    CALayer *matchedOverlay = nil;

    CALayer *matchedAccessory = nil;

    CGFloat matchedError = CGFLOAT_MAX;

    NSUInteger matches = 0;

    NSUInteger accessoryCount = 0;

    NSUInteger overlayCount = 0;

    for (CALayer *sibling in siblings) {

        if (sibling == containerLayer) {
            continue;
        }

        if (![self layer:sibling
                   hasOwnerClass:
                    @"SBFluidSwitcherSpaceOverlayAccessoryView"]) {

            continue;
        }

        if (sibling.hidden) {
            continue;
        }

        accessoryCount++;

        CGRect accessoryRect = CGRectZero;

        if (![self getScreenRect:&accessoryRect
                        forLayer:sibling
                          window:window]) {

            continue;
        }

        CGFloat accessoryError =
            [self geometryErrorBetween:containerRect
                                   and:accessoryRect];

        if (accessoryError >
            GN_ICON_MAX_GEOMETRY_ERROR) {

            continue;
        }

        NSMutableArray<CALayer *> *candidates =
            [NSMutableArray array];

        [self collectOverlayLayers:sibling
                             depth:0
                           results:candidates];

        overlayCount += candidates.count;

        for (CALayer *candidate in candidates) {

            if (candidate.hidden) {
                continue;
            }

            if ([self layer:candidate
                  isDescendantOfLayer:containerLayer]) {

                continue;
            }

            CGRect candidateRect = CGRectZero;

            if (![self getScreenRect:&candidateRect
                            forLayer:candidate
                              window:window]) {

                continue;
            }

            CGFloat error =
                [self geometryErrorBetween:containerRect
                                       and:candidateRect];

            if (error >
                GN_ICON_MAX_GEOMETRY_ERROR) {

                continue;
            }

            matches++;

            matchedOverlay = candidate;

            matchedAccessory = sibling;

            matchedError = error;
        }
    }

    // If the hierarchy is ambiguous, do nothing.

    if (matches != 1 ||
        !matchedOverlay ||
        !matchedAccessory ||
        self.visitedCount >=
            GN_ICON_MAX_SEARCH_LAYERS) {

        if (self.searchAttempts == 1 ||
            self.searchAttempts == 4) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] ICONDELAY search | accessories=%lu | overlays=%lu | matches=%lu | visited=%lu",
                (unsigned long)accessoryCount,
                (unsigned long)overlayCount,
                (unsigned long)matches,
                (unsigned long)self.visitedCount
            );
        }

        return NO;
    }

    // Do not override an existing animation
    // using our own dedicated key.

    if ([matchedOverlay
            animationForKey:GNIconAnimationKey]) {

        return NO;
    }

    self.overlayLayer = matchedOverlay;

    self.accessoryLayer = matchedAccessory;

    self.overlayIdentified = YES;

    CALayer *presentation =
        (CALayer *)matchedOverlay.presentationLayer;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONDELAY FOUND | owner=%{public}@ | error=%.2f | opacity=%.3f | display=%.3f | visited=%lu",
        NSStringFromClass(
            [matchedOverlay.delegate class]
        ),
        (double)matchedError,
        (double)matchedOverlay.opacity,
        presentation
            ? (double)presentation.opacity
            : -1.0,
        (unsigned long)self.visitedCount
    );

    return YES;
}

#pragma mark - Validation

- (BOOL)validateOverlay {

    UIView *container = self.container;

    CALayer *overlay = self.overlayLayer;

    CALayer *accessory = self.accessoryLayer;

    if (!container ||
        !container.window ||
        !overlay ||
        !accessory ||
        overlay.hidden ||
        accessory.hidden) {

        return NO;
    }

    if (accessory.superlayer !=
        container.layer.superlayer) {

        return NO;
    }

    if (![self layer:overlay
              isDescendantOfLayer:accessory]) {

        return NO;
    }

    CGRect containerRect = CGRectZero;

    CGRect overlayRect = CGRectZero;

    if (![self getScreenRect:&containerRect
                    forLayer:container.layer
                      window:container.window]) {

        return NO;
    }

    if (![self getScreenRect:&overlayRect
                    forLayer:overlay
                      window:container.window]) {

        return NO;
    }

    CGFloat error =
        [self geometryErrorBetween:containerRect
                               and:overlayRect];

    return error <= GN_ICON_MAX_GEOMETRY_ERROR;
}

#pragma mark - Temporary opacity override

- (void)removeOpacityOverride {

    CALayer *layer = self.overlayLayer;

    if (!self.overrideInstalled) {
        return;
    }

    self.overrideInstalled = NO;

    @try {

        if (layer) {

            [layer removeAnimationForKey:
                GNIconAnimationKey];
        }

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONDELAY restore exception: %{public}@",
            exception.reason
        );
    }
}

- (void)applyOpacity:(CGFloat)opacity
               morph:(CGFloat)morph {

    CALayer *layer = self.overlayLayer;

    if (!layer) {
        return;
    }

    opacity = [self clamp:opacity];

    // Never permanently modify the model opacity.

    CABasicAnimation *animation =
        [CABasicAnimation
            animationWithKeyPath:@"opacity"];

    animation.fromValue = @(opacity);

    animation.toValue = @(opacity);

    animation.duration =
        GN_ICON_OVERRIDE_DURATION;

    animation.removedOnCompletion = YES;

    animation.additive = NO;

    animation.cumulative = NO;

    animation.timingFunction =
        [CAMediaTimingFunction
            functionWithName:
                kCAMediaTimingFunctionLinear];

    [CATransaction begin];

    @try {

        [CATransaction setDisableActions:YES];

        [layer addAnimation:animation
                     forKey:GNIconAnimationKey];

        self.overrideInstalled = YES;

    } @finally {

        [CATransaction commit];
    }

    self.lastOpacity = opacity;

    self.updateCount++;

    if (self.updateCount == 1 ||
        self.updateCount % 4 == 0) {

        CALayer *presentation =
            (CALayer *)layer.presentationLayer;

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONDELAY UPDATE | morph=%.1f%% | requested=%.3f | display=%.3f | model=%.3f | updates=%lu",
            (double)(morph * 100.0),
            (double)opacity,
            presentation
                ? (double)presentation.opacity
                : -1.0,
            (double)layer.opacity,
            (unsigned long)self.updateCount
        );
    }
}

#pragma mark - Public API

- (void)beginWithContainer:(UIView *)container
               targetRect:(CGRect)targetRect {

    [self finish];

    if (!GN_DELAYED_ICON_ENABLED) {
        return;
    }

    if (!container ||
        !container.window ||
        CGRectIsEmpty(targetRect) ||
        CGRectIsNull(targetRect)) {

        return;
    }

    Class overlayClass =
        NSClassFromString(
            @"SBFluidSwitcherIconOverlayView"
        );

    Class accessoryClass =
        NSClassFromString(
            @"SBFluidSwitcherSpaceOverlayAccessoryView"
        );

    if (!overlayClass || !accessoryClass) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONDELAY unavailable | overlay=%d | accessory=%d",
            (int)(overlayClass != Nil),
            (int)(accessoryClass != Nil)
        );

        return;
    }

    self.container = container;

    self.targetRect = targetRect;

    self.running = YES;
os_log(
    OS_LOG_DEFAULT,
    "[Genie15] ICONDELAY MODE | "
    "fullSuppression=%d | "
    "overrideDuration=%.3fs",
    (int)GN_FULL_ICON_SUPPRESSION,
    (double)GN_ICON_OVERRIDE_DURATION
);

    self.completed = NO;

    self.overlayIdentified = NO;

    self.overrideInstalled = NO;

    self.searchAttempts = 0;

    self.updateCount = 0;

    self.lastOpacity = -1.0;

    self.startTime = CACurrentMediaTime();

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONDELAY START | fade=%.0f%%-%.0f%% | target=%{public}@",
        GN_ICON_FADE_START * 100.0,
        GN_ICON_FADE_END * 100.0,
        NSStringFromCGRect(targetRect)
    );
}

- (void)inspectContainer:(UIView *)container
                    morph:(CGFloat)morph
                 progress:(CGFloat)progress {

    if (!self.running ||
        self.completed ||
        !container ||
        container != self.container) {

        return;
    }

    @try {

        if (!isfinite(morph) ||
            !isfinite(progress)) {

            [self finish];

            return;
        }

        morph = [self clamp:morph];

        if (!GN_FULL_ICON_SUPPRESSION &&
    morph >= GN_ICON_FADE_END) {

            [self removeOpacityOverride];

            self.completed = YES;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] ICONDELAY RELEASED | morph=%.1f%% | updates=%lu",
                (double)(morph * 100.0),
                (unsigned long)self.updateCount
            );

            return;
        }

        if (!self.overlayIdentified) {

            if (self.searchAttempts >= 6) {

                self.completed = YES;

                os_log(
                    OS_LOG_DEFAULT,
                    "[Genie15] ICONDELAY NOT FOUND"
                );

                return;
            }

            self.searchAttempts++;

            BOOL found =
                [self findOverlayForContainer:container];

            if (!found) {
                return;
            }
        }

        if (![self validateOverlay]) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] ICONDELAY validation failed"
            );

            [self finish];

            return;
        }

        CGFloat opacity =
            [self opacityForMorph:morph];

        [self applyOpacity:opacity
                     morph:morph];

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONDELAY exception: %{public}@",
            exception.reason
        );

        [self finish];
    }
}

- (void)finish {

    BOOL wasRunning = self.running;

    NSUInteger updates = self.updateCount;

    BOOL found = self.overlayIdentified;

    CFTimeInterval duration = 0.0;

    if (wasRunning) {

        duration =
            CACurrentMediaTime() -
            self.startTime;
    }

    self.running = NO;

    [self removeOpacityOverride];

    self.container = nil;

    self.overlayLayer = nil;

    self.accessoryLayer = nil;

    self.overlayIdentified = NO;

    self.completed = NO;

    self.searchAttempts = 0;

    self.updateCount = 0;

    self.visitedCount = 0;

    self.lastOpacity = -1.0;

    self.startTime = 0.0;

    self.targetRect = CGRectZero;

    if (wasRunning) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONDELAY FINISHED | found=%d | updates=%lu | duration=%.3fs",
            (int)found,
            (unsigned long)updates,
            duration
        );
    }
}

@end