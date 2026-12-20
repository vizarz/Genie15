#import "GNClosingProbe.h"
#import "GNNativeMesh.h"
#import "GNGenieAnimator.h"
#import "GNIconTransitionProbe.h"
#import "GNSourceIconProbe.h"
#import "GNContentRetention.h"
#import "GNTimingProbe.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_CLOSE_IDLE_FPS 20
#define GN_CLOSE_ACTIVE_FPS 60

#define GN_CLOSE_IDLE_DELAY 0.45
#define GN_CLOSE_MOVEMENT_THRESHOLD 0.35

#define GN_CLOSE_MORPH_THRESHOLD 0.020
#define GN_CLOSE_END_PROGRESS 0.015

#define GN_CLOSE_MAX_DURATION 1.5
#define GN_CLOSE_STALL_DURATION 0.30

#define GN_CLOSE_MIN_PROGRESS_CHANGE 0.0005

#define GN_CLOSE_PRESENTATION_GRACE 3.0

#pragma mark - Container state

@interface GNClosingState : NSObject

@property (nonatomic, assign) NSUInteger identifier;

@property (nonatomic, assign) BOOL hasRect;

@property (nonatomic, assign) CGRect lastRect;

@property (nonatomic, assign) CGFloat lastProgress;

@property (nonatomic, assign) CGFloat lastLoggedProgress;

@property (nonatomic, assign) CFTimeInterval lastLogTime;

@property (nonatomic, assign) NSInteger direction;

@end

@implementation GNClosingState
@end

#pragma mark - Probe

@interface GNClosingProbe ()

@property (nonatomic, strong)
    NSHashTable<UIView *> *containers;

@property (nonatomic, strong)
    NSMapTable<UIView *, GNClosingState *> *states;

@property (nonatomic, weak)
    UIView *openingContainer;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    NSUInteger nextIdentifier;

@property (nonatomic, assign)
    BOOL running;
// Closing animation state

@property (nonatomic, assign)
    BOOL closingActive;

@property (nonatomic, assign)
    BOOL sawFullScreen;

@property (nonatomic, weak)
    CALayer *closingLayer;

@property (nonatomic, strong)
    id closingInstalledMesh;

@property (nonatomic, assign)
    CGFloat previousWidthProgress;

@property (nonatomic, assign)
    CGFloat previousMorph;

@property (nonatomic, assign)
    CGFloat lastAppliedMorph;

@property (nonatomic, assign)
    CFTimeInterval closingStartTime;

@property (nonatomic, assign)
    CFTimeInterval closingLastMovementTime;

@property (nonatomic, assign)
    NSUInteger closingMeshUpdates;

@property (nonatomic, assign)
    CGRect openingScreenBounds;
#pragma mark - Adaptive observation

@property (nonatomic, assign)
    BOOL highFrequencyMode;

@property (nonatomic, assign)
    BOOL hasLastObservedRect;

@property (nonatomic, assign)
    CGRect lastObservedRect;

@property (nonatomic, assign)
    CFTimeInterval lastGeometryMovement;

@property (nonatomic, assign)
    CFTimeInterval presentationLostTime;

@property (nonatomic, assign)
    BOOL closingBlocked;

@property (nonatomic, assign)
    NSUInteger observationCallbacks;

@property (nonatomic, assign)
    NSUInteger highFrequencyCallbacks;
@end

@implementation GNClosingProbe

#pragma mark - Singleton

+ (instancetype)sharedInstance {

    static GNClosingProbe *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        instance = [[GNClosingProbe alloc] init];
    });

    return instance;
}

- (instancetype)init {

    self = [super init];

    if (self) {

        _containers =
            [NSHashTable weakObjectsHashTable];

        _states =
            [NSMapTable weakToStrongObjectsMapTable];

        _nextIdentifier = 1;
    }

    return self;
}

#pragma mark - State management

- (GNClosingState *)stateForContainer:(UIView *)container {

    GNClosingState *state =
        [self.states objectForKey:container];

    if (!state) {

        state = [[GNClosingState alloc] init];

        state.identifier = self.nextIdentifier++;

        state.hasRect = NO;

        state.lastProgress = -1.0;

        state.lastLoggedProgress = -1.0;

        state.direction = 0;

        state.lastLogTime = 0.0;

        [self.states setObject:state
                        forKey:container];
    }

    return state;
}

- (double)elapsedMilliseconds {

    return (CACurrentMediaTime() - self.startTime)
        * 1000.0;
}

#pragma mark - Container registration

- (void)registerContainer:(UIView *)container {

    if (!container) {
        return;
    }

    BOOL alreadyRegistered =
        [self.containers containsObject:container];

    [self.containers addObject:container];

    if (!self.running || alreadyRegistered) {
        return;
    }

    GNClosingState *state =
        [self stateForContainer:container];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE +%.0fms | #%lu ATTACHED | class=%{public}@ | original=%d",
        [self elapsedMilliseconds],
        (unsigned long)state.identifier,
        NSStringFromClass(container.class),
        (int)(container == self.openingContainer)
    );
}
- (void)unregisterContainer:(UIView *)container {

    if (!container) {
        return;
    }

    if (self.running &&
        container == self.openingContainer) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE GENIE original container detached"
        );

        [self finishClosingAnimationWithReason:
            @"CONTAINER DETACHED"];

        [self stop];
    }

    [self.containers removeObject:container];

    [self.states removeObjectForKey:container];
}

#pragma mark - Presentation geometry

- (BOOL)getPresentationRect:(CGRect *)result
                    forView:(UIView *)view {

    if (!view || !result) {
        return NO;
    }

    UIWindow *window = view.window;

    if (!window ||
        view.hidden ||
        window.hidden) {

        return NO;
    }

    CALayer *presentation =
        (CALayer *)view.layer.presentationLayer;

    CALayer *windowPresentation =
        (CALayer *)window.layer.presentationLayer;

    if (!presentation ||
        !windowPresentation) {

        return NO;
    }

    CALayer *current = presentation;

    NSUInteger depth = 0;

    BOOL sameTree = NO;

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

#pragma mark - Progress

- (CGFloat)progressForRect:(CGRect)rect
              screenBounds:(CGRect)screenBounds {

    CGFloat iconWidth =
        CGRectGetWidth(self.targetRect);

    CGFloat screenWidth =
        CGRectGetWidth(screenBounds);

    CGFloat range = screenWidth - iconWidth;

    if (range <= 1.0) {
        return 1.0;
    }

    CGFloat value =
        (CGRectGetWidth(rect) - iconWidth) / range;

    return MAX(0.0, MIN(1.0, value));
}
#pragma mark - Adaptive display link

- (void)resetAdaptiveObservation {

    self.highFrequencyMode = NO;

    self.hasLastObservedRect = NO;

    self.lastObservedRect = CGRectZero;

    self.lastGeometryMovement =
        CACurrentMediaTime();

    self.presentationLostTime = 0.0;

    self.closingBlocked = NO;

    self.observationCallbacks = 0;

    self.highFrequencyCallbacks = 0;
}

- (void)setHighFrequencyObservation:(BOOL)enabled {

    if (!self.displayLink) {
        return;
    }

    if (self.highFrequencyMode == enabled) {
        return;
    }

    self.highFrequencyMode = enabled;

    NSInteger requestedFPS =
        enabled
            ? GN_CLOSE_ACTIVE_FPS
            : GN_CLOSE_IDLE_FPS;

    self.displayLink.preferredFramesPerSecond =
        requestedFPS;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ADAPTIVE mode=%{public}@ | requestedFPS=%ld",
        enabled ? @"ACTIVE" : @"IDLE",
        (long)requestedFPS
    );
}

- (CGFloat)geometryDifferenceFromRect:(CGRect)first
                               toRect:(CGRect)second {

    CGFloat dx =
        fabs(
            CGRectGetMinX(first) -
            CGRectGetMinX(second)
        );

    CGFloat dy =
        fabs(
            CGRectGetMinY(first) -
            CGRectGetMinY(second)
        );

    CGFloat dw =
        fabs(
            CGRectGetWidth(first) -
            CGRectGetWidth(second)
        );

    CGFloat dh =
        fabs(
            CGRectGetHeight(first) -
            CGRectGetHeight(second)
        );

    return MAX(
        MAX(dx, dy),
        MAX(dw, dh)
    );
}

- (void)updateObservationFrequencyForRect:
    (CGRect)rect
                                    time:
    (CFTimeInterval)now {

    if (!self.hasLastObservedRect) {

        self.hasLastObservedRect = YES;

        self.lastObservedRect = rect;

        self.lastGeometryMovement = now;

        return;
    }

    CGFloat difference =
        [self geometryDifferenceFromRect:
            self.lastObservedRect
                                 toRect:rect];

    self.lastObservedRect = rect;

    BOOL moving =
        difference >= GN_CLOSE_MOVEMENT_THRESHOLD;

    if (moving || self.closingActive) {

        self.lastGeometryMovement = now;

        [self setHighFrequencyObservation:YES];

        return;
    }

    CFTimeInterval idleDuration =
        now - self.lastGeometryMovement;

    if (idleDuration >= GN_CLOSE_IDLE_DELAY) {

        [self setHighFrequencyObservation:NO];
    }
}
#pragma mark - Native Genie closing

- (CGFloat)clampedValue:(CGFloat)value {

    return MAX(0.0, MIN(1.0, value));
}

- (CGFloat)iconMorphForRect:(CGRect)rect
               screenBounds:(CGRect)screenBounds {

    CGFloat screenWidth =
        CGRectGetWidth(screenBounds);

    CGFloat screenHeight =
        CGRectGetHeight(screenBounds);

    CGFloat currentWidth =
        CGRectGetWidth(rect);

    CGFloat currentHeight =
        CGRectGetHeight(rect);

    CGFloat targetWidth =
        CGRectGetWidth(self.targetRect);

    CGFloat targetHeight =
        CGRectGetHeight(self.targetRect);

    if (screenWidth <= 0.0 ||
        screenHeight <= 0.0 ||
        currentWidth <= 0.0 ||
        currentHeight <= 0.0 ||
        targetWidth <= 0.0 ||
        targetHeight <= 0.0) {

        return 0.0;
    }

    CGFloat screenAspect =
        screenHeight / screenWidth;

    CGFloat currentAspect =
        currentHeight / currentWidth;

    CGFloat targetAspect =
        targetHeight / targetWidth;

    CGFloat aspectRange =
        screenAspect - targetAspect;

    // Portrait only for this experimental build.

    if (aspectRange <= 0.05) {
        return 0.0;
    }

    CGFloat morph =
        (screenAspect - currentAspect) /
        aspectRange;

    if (!isfinite(morph)) {
        return 0.0;
    }

    return [self clampedValue:morph];
}

- (void)resetClosingState {

    self.closingActive = NO;

    self.sawFullScreen = NO;

    self.closingLayer = nil;

    self.closingInstalledMesh = nil;

    self.previousWidthProgress = -1.0;

    self.previousMorph = -1.0;

    self.lastAppliedMorph = -1.0;

    self.closingStartTime = 0.0;

    self.closingLastMovementTime = 0.0;

    self.closingMeshUpdates = 0;

    self.openingScreenBounds = CGRectZero;
}

- (void)finishClosingAnimationWithReason:(NSString *)reason {
    if (self.closingActive) {
        [[GNTimingProbe sharedInstance]
            finishWithReason:reason];
    }

    [[GNContentRetention sharedInstance]
        finishWithReason:reason];
    [[GNSourceIconProbe sharedInstance]
        finishClosingWithReason:reason];
    [[GNIconTransitionProbe sharedInstance] finish];
    BOOL wasActive = self.closingActive;
    if (wasActive) {

        self.closingBlocked = YES;

        self.sawFullScreen = NO;
    }
    NSUInteger updates =
        self.closingMeshUpdates;

    CFTimeInterval duration = 0.0;

    if (wasActive) {

        duration =
            CACurrentMediaTime() -
            self.closingStartTime;
    }

    CALayer *layer = self.closingLayer;

    id installedMesh = self.closingInstalledMesh;

    self.closingActive = NO;

    @try {

        if (layer && installedMesh) {

            id currentMesh =
                [GNNativeMesh meshForLayer:layer];

            // Only restore a mesh that still belongs to us.

            if (currentMesh == installedMesh) {

                [GNNativeMesh setMesh:nil
                             forLayer:layer];
            }
        }

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE GENIE restore exception: %{public}@",
            exception.reason
        );
    }

    self.closingLayer = nil;

    self.closingInstalledMesh = nil;

    self.lastAppliedMorph = -1.0;

    self.closingStartTime = 0.0;

    self.closingLastMovementTime = 0.0;

    if (wasActive) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE GENIE FINISHED | reason=%{public}@ | updates=%lu | duration=%.3fs",
            reason,
            (unsigned long)updates,
            duration
        );
    }
}

- (void)beginClosingAnimationForView:(UIView *)view
                          progress:(CGFloat)progress
                             morph:(CGFloat)morph {

    if (self.closingActive ||
        !view ||
        !view.window) {

        return;
    }

    if (view != self.openingContainer) {
        return;
    }

    if (![GNNativeMesh isSupported]) {
        return;
    }

    CALayer *layer = view.layer;

    if (!layer) {
        return;
    }

    id existingMesh =
        [GNNativeMesh meshForLayer:layer];

    if (existingMesh) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE GENIE SKIPPED | existing mesh"
        );

        return;
    }

    self.closingActive = YES;

    self.closingLayer = layer;

    self.closingInstalledMesh = nil;

    self.closingStartTime =
        CACurrentMediaTime();

    self.closingLastMovementTime =
        self.closingStartTime;

    self.closingMeshUpdates = 0;

    self.lastAppliedMorph = -1.0;
    [[GNIconTransitionProbe sharedInstance]
        beginWithContainer:view
        targetRect:self.targetRect];    
    [[GNSourceIconProbe sharedInstance]
        beginClosingWithTargetRect:self.targetRect];
    [[GNContentRetention sharedInstance]
    beginWithContainer:view
    targetRect:self.targetRect];
    [[GNTimingProbe sharedInstance]
    beginWithContainer:view
    closing:YES];
    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE GENIE START | class=%{public}@ | P=%.1f%% | morph=%.1f%% | target=%{public}@",
        NSStringFromClass(view.class),
        (double)(progress * 100.0),
        (double)(morph * 100.0),
        NSStringFromCGRect(self.targetRect)
    );
}

- (void)applyClosingMeshForView:(UIView *)view
                     progress:(CGFloat)progress
                        morph:(CGFloat)morph
                 screenBounds:(CGRect)screenBounds {

    if (!self.closingActive) {
        return;
    }

    CALayer *layer = self.closingLayer;

    if (!layer ||
        !view ||
        !view.window ||
        view != self.openingContainer ||
        view.layer != layer) {

        [self finishClosingAnimationWithReason:
            @"VIEW LOST"];

        return;
    }

    CFTimeInterval now =
        CACurrentMediaTime();

    if (now - self.closingStartTime >
        GN_CLOSE_MAX_DURATION) {

        [self finishClosingAnimationWithReason:
            @"ACTIVE TIMEOUT"];

        return;
    }

    if (self.closingInstalledMesh) {

        id currentMesh =
            [GNNativeMesh meshForLayer:layer];

        if (currentMesh !=
            self.closingInstalledMesh) {

            [self finishClosingAnimationWithReason:
                @"MESH REPLACED"];

            return;
        }
    }

    if (self.lastAppliedMorph >= 0.0) {

        CGFloat change =
            fabs(morph - self.lastAppliedMorph);

        if (change <
            GN_CLOSE_MIN_PROGRESS_CHANGE) {

            if (now -
                self.closingLastMovementTime >
                GN_CLOSE_STALL_DURATION) {

                [self finishClosingAnimationWithReason:
                    @"STALLED"];
            }

            return;
        }
    }

    CGFloat adjustedMorph =
        (morph - GN_CLOSE_MORPH_THRESHOLD) /
        (1.0 - GN_CLOSE_MORPH_THRESHOLD);

    adjustedMorph =
        [self clampedValue:adjustedMorph];

    // Same native engine as opening.
    // Opening: 0 -> 1
    // Closing: 1 -> 0

    CGFloat meshProgress =
        1.0 - adjustedMorph;

    GNAnimationStyle style =
        GNAnimationStyleMacOS;

    id mesh =
        [GNNativeMesh
            systemMeshWithProgress:meshProgress
            targetRect:self.targetRect
            screenBounds:screenBounds
            style:style
            closing:YES];

    if (!mesh) {

        [self finishClosingAnimationWithReason:
            @"MESH CREATION FAILED"];

        return;
    }

    // Retain a reference even if the getter throws.

    self.closingInstalledMesh = mesh;

    [GNNativeMesh setMesh:mesh
                 forLayer:layer];

    id assignedMesh =
        [GNNativeMesh meshForLayer:layer];

    if (!assignedMesh) {

        [self finishClosingAnimationWithReason:
            @"MESH ASSIGNMENT FAILED"];

        return;
    }

    self.closingInstalledMesh = assignedMesh;

    self.lastAppliedMorph = morph;

    self.closingLastMovementTime = now;

    self.closingMeshUpdates++;
    
    [[GNIconTransitionProbe sharedInstance]
        inspectContainer:view
        morph:morph
        progress:progress];    
    [[GNSourceIconProbe sharedInstance]
        inspectClosingMorph:morph];
    [[GNContentRetention sharedInstance]
    updateWithContainer:view
    morph:morph
    progress:progress];
    [[GNTimingProbe sharedInstance]
    inspectContainer:view
    progress:progress];
    if (self.closingMeshUpdates == 1 ||
        self.closingMeshUpdates % 5 == 0) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE GENIE MESH | P=%.1f%% | morph=%.1f%% | meshP=%.1f%% | updates=%lu",
            (double)(progress * 100.0),
            (double)(morph * 100.0),
            (double)(meshProgress * 100.0),
            (unsigned long)self.closingMeshUpdates
        );
    }
}

- (void)processClosingForContainer:
    (UIView *)container
                              rect:(CGRect)rect
                      screenBounds:(CGRect)screenBounds {

    // Never deform neighboring cards.

    if (!container ||
        container != self.openingContainer) {

        return;
    }

    if (!self.running) {
        return;
    }

    // Do not reuse icon coordinates after a rotation.

    if (!CGRectEqualToRect(
            screenBounds,
            self.openingScreenBounds
        )) {

        [self finishClosingAnimationWithReason:
            @"SCREEN CHANGED"];

        [self stop];

        return;
    }

    CGFloat progress =
        [self progressForRect:rect
                 screenBounds:screenBounds];

    CGFloat morph =
        [self iconMorphForRect:rect
                  screenBounds:screenBounds];

    CGPoint center = CGPointMake(
        CGRectGetMidX(rect),
        CGRectGetMidY(rect)
    );

    BOOL visible =
        CGRectContainsPoint(screenBounds, center);

    CGFloat previousProgress =
        self.previousWidthProgress;

    CGFloat previousMorph =
        self.previousMorph;

    self.previousWidthProgress = progress;

    self.previousMorph = morph;

    if (!visible) {

        if (self.closingActive) {

            [self finishClosingAnimationWithReason:
                @"OFFSCREEN"];
        }

        self.sawFullScreen = NO;

        return;
    }

    // Confirm an actual fullscreen application.
    // Width alone is not sufficient.

        BOOL fullscreen =
        progress >= 0.98 &&
        morph < GN_CLOSE_MORPH_THRESHOLD &&
        fabs(CGRectGetMidX(rect) -
             CGRectGetMidX(screenBounds)) < 20.0 &&
        fabs(CGRectGetMidY(rect) -
             CGRectGetMidY(screenBounds)) < 30.0;

    if (fullscreen && !self.closingActive) {

        if (self.closingBlocked) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CLOSE GENIE rearmed after fullscreen"
            );
        }

        self.sawFullScreen = YES;

        self.closingBlocked = NO;
    }

    if (!self.sawFullScreen ||
        self.closingBlocked) {

        return;
    }

    // Normal completion at the icon.

    if (progress <= GN_CLOSE_END_PROGRESS &&
        morph >= 0.80) {

        CGFloat dx =
            CGRectGetMidX(rect) -
            CGRectGetMidX(self.targetRect);

        CGFloat dy =
            CGRectGetMidY(rect) -
            CGRectGetMidY(self.targetRect);

        CGFloat distance = hypot(dx, dy);

        NSString *reason =
            distance <= 30.0
                ? @"CLOSED"
                : @"END TARGET MISMATCH";

        [self finishClosingAnimationWithReason:
            reason];

        [self stop];

        return;
    }

    // The application returned to its normal aspect
    // ratio or the closing gesture was cancelled.

    if (self.closingActive &&
        morph <= GN_CLOSE_MORPH_THRESHOLD) {

        [self finishClosingAnimationWithReason:
            @"CANCELLED"];

        return;
    }

    if (self.closingActive) {

        if (previousProgress >= 0.0 &&
            previousMorph >= 0.0 &&
            progress > previousProgress + 0.025 &&
            morph < previousMorph - 0.025) {

            [self finishClosingAnimationWithReason:
                @"REVERSED"];

            return;
        }

        [self applyClosingMeshForView:container
                            progress:progress
                               morph:morph
                        screenBounds:screenBounds];

        return;
    }

    // Not enough information on the first sample.

    if (previousProgress < 0.0 ||
        previousMorph < 0.0) {

        return;
    }

    // Ignore normal switcher scaling.

    if (morph <= GN_CLOSE_MORPH_THRESHOLD) {
        return;
    }

    // Do not start on the last few frames.

    if (progress < 0.035 ||
        progress > 0.98) {

        return;
    }

    BOOL shrinking =
        progress < previousProgress - 0.0005;

    BOOL becomingIcon =
        morph > previousMorph + 0.0005;

    if (!shrinking || !becomingIcon) {
        return;
    }

    // Ensure that this card is still reasonably
    // close to the stored icon at smaller sizes.

    CGFloat dx =
        CGRectGetMidX(rect) -
        CGRectGetMidX(self.targetRect);

    CGFloat dy =
        CGRectGetMidY(rect) -
        CGRectGetMidY(self.targetRect);

    CGFloat distance = hypot(dx, dy);

    CGFloat screenDiagonal = hypot(
        CGRectGetWidth(screenBounds),
        CGRectGetHeight(screenBounds)
    );

    CGFloat allowedDistance =
        screenDiagonal * (1.0 - morph) + 40.0;

    if (distance > allowedDistance) {
        return;
    }

    [self beginClosingAnimationForView:container
                            progress:progress
                               morph:morph];

    if (self.closingActive) {

        [self applyClosingMeshForView:container
                            progress:progress
                               morph:morph
                        screenBounds:screenBounds];
    }
}
- (void)startAfterOpeningContainer:(UIView *)container
                       targetRect:(CGRect)targetRect {

    [self stop];

    if (!container ||
        !container.window ||
        CGRectIsEmpty(targetRect) ||
        CGRectIsNull(targetRect) ||
        CGRectIsInfinite(targetRect)) {

        return;
    }

    if (![GNNativeMesh isSupported]) {
        return;
    }

    [self resetClosingState];

    [self resetAdaptiveObservation];

    self.openingContainer = container;

    self.targetRect = targetRect;

    self.openingScreenBounds =
        container.window.screen.bounds;

    self.startTime =
        CACurrentMediaTime();

    self.running = YES;

    self.nextIdentifier = 1;

    [self.states removeAllObjects];

    [self.containers addObject:container];

    GNClosingState *originalState =
        [self stateForContainer:container];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE GENIE ARMED | original=#%lu | class=%{public}@ | target=%{public}@ | adaptive=YES",
        (unsigned long)originalState.identifier,
        NSStringFromClass(container.class),
        NSStringFromCGRect(targetRect)
    );

    self.displayLink =
        [CADisplayLink
            displayLinkWithTarget:self
            selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond =
        GN_CLOSE_IDLE_FPS;

    [self.displayLink
        addToRunLoop:[NSRunLoop mainRunLoop]
        forMode:NSRunLoopCommonModes];
}
- (void)sampleContainer:(UIView *)container
                   time:(CFTimeInterval)now {

    if (!container ||
        container != self.openingContainer) {

        return;
    }

    if (!container.window) {

        [self finishClosingAnimationWithReason:
            @"WINDOW LOST"];

        [self stop];

        return;
    }

    CGRect rect = CGRectZero;

    BOOL available =
        [self getPresentationRect:&rect
                           forView:container];

    if (!available) {

        if (self.closingActive) {

            [self finishClosingAnimationWithReason:
                @"PRESENTATION LOST"];

            [self stop];

            return;
        }

        if (self.presentationLostTime <= 0.0) {

            self.presentationLostTime = now;
        }

        self.hasLastObservedRect = NO;

        self.previousWidthProgress = -1.0;

        self.previousMorph = -1.0;

        [self setHighFrequencyObservation:NO];

        if (now - self.presentationLostTime >
            GN_CLOSE_PRESENTATION_GRACE) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] ADAPTIVE presentation unavailable for %.1fs",
                (double)GN_CLOSE_PRESENTATION_GRACE
            );

            [self stop];
        }

        return;
    }

    self.presentationLostTime = 0.0;

    CGRect screenBounds =
        container.window.screen.bounds;

    [self updateObservationFrequencyForRect:rect
                                      time:now];

    [self processClosingForContainer:container
                               rect:rect
                       screenBounds:screenBounds];

    if (self.closingActive) {

        [self setHighFrequencyObservation:YES];
    }
}
- (void)tick:(CADisplayLink *)link {

    @autoreleasepool {

        if (!self.running ||
            link != self.displayLink) {

            return;
        }

        self.observationCallbacks++;

        if (self.highFrequencyMode) {

            self.highFrequencyCallbacks++;
        }

        CFTimeInterval now =
            CACurrentMediaTime();

        @try {

            UIView *container =
                self.openingContainer;

            if (!container) {

                [self finishClosingAnimationWithReason:
                    @"CONTAINER RELEASED"];

                [self stop];

                return;
            }

            [self sampleContainer:container
                             time:now];

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CLOSE GENIE exception: %{public}@",
                exception.reason
            );

            [self finishClosingAnimationWithReason:
                @"EXCEPTION"];

            [self stop];
        }
    }
}

#pragma mark - Home screen lifecycle

- (void)homeWillAppear {

    if (!self.running) {
        return;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE +%.0fms | HOME WILL APPEAR",
        [self elapsedMilliseconds]
    );
}

- (void)homeDidAppear {

    if (!self.running) {
        return;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE +%.0fms | HOME DID APPEAR",
        [self elapsedMilliseconds]
    );
}

- (void)homeWillDisappear {

    if (!self.running) {
        return;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE +%.0fms | HOME WILL DISAPPEAR",
        [self elapsedMilliseconds]
    );
}

- (void)homeDidDisappear {

    if (!self.running) {
        return;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE +%.0fms | HOME DID DISAPPEAR",
        [self elapsedMilliseconds]
    );
}

#pragma mark - Stop
- (void)stop {
    [[GNContentRetention sharedInstance]
    finishWithReason:@"STOPPED"];
    [[GNIconTransitionProbe sharedInstance] finish];
    [[GNSourceIconProbe sharedInstance]
        finishClosingWithReason:@"STOPPED"];
    BOOL wasRunning = self.running;

    CFTimeInterval duration = 0.0;

    if (wasRunning) {

        duration =
            CACurrentMediaTime() -
            self.startTime;
    }

    NSUInteger callbacks =
        self.observationCallbacks;

    NSUInteger activeCallbacks =
        self.highFrequencyCallbacks;

    self.running = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    if (self.closingActive ||
        self.closingInstalledMesh) {

        [self finishClosingAnimationWithReason:
            @"STOPPED"];
    }

    self.openingContainer = nil;

    [self.states removeAllObjects];

    [self resetClosingState];

    [self resetAdaptiveObservation];

    if (wasRunning) {

        double averageFrequency =
            duration > 0.0
                ? (double)callbacks / duration
                : 0.0;

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ADAPTIVE STOP | duration=%.3fs | callbacks=%lu | activeCallbacks=%lu | average=%.1fHz",
            duration,
            (unsigned long)callbacks,
            (unsigned long)activeCallbacks,
            averageFrequency
        );
    }
}

@end