#import "GNClosingProbe.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_CLOSE_PROBE_DURATION 20.0
#define GN_CLOSE_PROBE_FPS 30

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

    if (self.running) {

        GNClosingState *state =
            [self stateForContainer:container];

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE +%.0fms | #%lu DETACHED | class=%{public}@ | original=%d | lastP=%.1f%%",
            [self elapsedMilliseconds],
            (unsigned long)state.identifier,
            NSStringFromClass(container.class),
            (int)(container == self.openingContainer),
            (double)(state.lastProgress * 100.0)
        );

        state.hasRect = NO;
    }

    [self.containers removeObject:container];

    // Preserve the weak-key state during this probe.
    // The same container may reconnect to a window.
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

#pragma mark - Start

- (void)startAfterOpeningContainer:(UIView *)container
                       targetRect:(CGRect)targetRect {

    if (!container ||
        CGRectIsEmpty(targetRect) ||
        CGRectIsNull(targetRect)) {

        return;
    }

    [self stop];

    self.openingContainer = container;

    self.targetRect = targetRect;

    self.startTime = CACurrentMediaTime();

    self.running = YES;

    self.nextIdentifier = 1;

    [self.states removeAllObjects];

    [self.containers addObject:container];

    GNClosingState *originalState =
        [self stateForContainer:container];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] CLOSE PROBE START | original=#%lu | class=%{public}@ | target=%{public}@ | containers=%lu",
        (unsigned long)originalState.identifier,
        NSStringFromClass(container.class),
        NSStringFromCGRect(targetRect),
        (unsigned long)self.containers.count
    );

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond =
        GN_CLOSE_PROBE_FPS;

    [self.displayLink
        addToRunLoop:[NSRunLoop mainRunLoop]
        forMode:NSRunLoopCommonModes];
}

#pragma mark - Sample container

- (void)sampleContainer:(UIView *)container
                   time:(CFTimeInterval)now {

    if (!container || !container.window) {
        return;
    }

    GNClosingState *state =
        [self stateForContainer:container];

    CGRect rect = CGRectZero;

    if (![self getPresentationRect:&rect
                           forView:container]) {

        if (state.hasRect) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CLOSE +%.0fms | #%lu PRESENTATION LOST",
                [self elapsedMilliseconds],
                (unsigned long)state.identifier
            );

            state.hasRect = NO;
            state.direction = 0;
        }

        return;
    }

    CGRect screenBounds =
        container.window.screen.bounds;

    CGFloat progress =
        [self progressForRect:rect
                 screenBounds:screenBounds];

    BOOL original =
        container == self.openingContainer;

    CGPoint center = CGPointMake(
        CGRectGetMidX(rect),
        CGRectGetMidY(rect)
    );

    BOOL centerVisible =
        CGRectContainsPoint(screenBounds, center);

    CGFloat targetDX =
        CGRectGetMidX(rect) -
        CGRectGetMidX(self.targetRect);

    CGFloat targetDY =
        CGRectGetMidY(rect) -
        CGRectGetMidY(self.targetRect);

    CGFloat targetDistance =
        hypot(targetDX, targetDY);

    BOOL firstSample = !state.hasRect;

    CGFloat delta = firstSample
        ? 0.0
        : progress - state.lastProgress;

    NSInteger direction = 0;

    if (delta < -0.0015) {

        direction = -1;

    } else if (delta > 0.0015) {

        direction = 1;
    }

    BOOL directionChanged =
        direction != 0 &&
        direction != state.direction;

    BOOL movedEnough =
        fabs(progress -
             state.lastLoggedProgress) >= 0.045;

    BOOL positionChanged =
        !firstSample &&
        (
            fabs(CGRectGetMinX(rect) -
                 CGRectGetMinX(state.lastRect)) > 1.0
            ||
            fabs(CGRectGetMinY(rect) -
                 CGRectGetMinY(state.lastRect)) > 1.0
        );

    BOOL periodicMovement =
        (now - state.lastLogTime) >= 0.15 &&
        (direction != 0 || positionChanged);

    BOOL reachedIcon =
        !firstSample &&
        progress <= 0.015 &&
        state.lastProgress > 0.015;

    BOOL reachedFullScreen =
        !firstSample &&
        progress >= 0.995 &&
        state.lastProgress < 0.995;

    BOOL shouldLog =
        firstSample ||
        directionChanged ||
        movedEnough ||
        periodicMovement ||
        reachedIcon ||
        reachedFullScreen;

    if (shouldLog) {

        NSString *movement = @"STILL";

        if (direction < 0) {

            movement = @"SHRINK";

        } else if (direction > 0) {

            movement = @"EXPAND";
        }

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE +%.0fms | #%lu %{public}@ | P=%.1f%% | x=%.1f y=%.1f w=%.1f h=%.1f | original=%d center=%d distance=%.1f",
            [self elapsedMilliseconds],
            (unsigned long)state.identifier,
            movement,
            (double)(progress * 100.0),
            (double)CGRectGetMinX(rect),
            (double)CGRectGetMinY(rect),
            (double)CGRectGetWidth(rect),
            (double)CGRectGetHeight(rect),
            (int)original,
            (int)centerVisible,
            (double)targetDistance
        );

        state.lastLoggedProgress = progress;

        state.lastLogTime = now;
    }

    if (reachedIcon) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE +%.0fms | #%lu ICON SIZE REACHED | distance=%.1f | original=%d",
            [self elapsedMilliseconds],
            (unsigned long)state.identifier,
            (double)targetDistance,
            (int)original
        );
    }

    if (reachedFullScreen) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE +%.0fms | #%lu FULLSCREEN REACHED | original=%d",
            [self elapsedMilliseconds],
            (unsigned long)state.identifier,
            (int)original
        );
    }

    if (direction != 0) {

        state.direction = direction;
    }

    state.lastProgress = progress;

    state.lastRect = rect;

    state.hasRect = YES;
}

#pragma mark - Display link

- (void)tick:(CADisplayLink *)link {

    @autoreleasepool {

        if (!self.running) {

            [self stop];

            return;
        }

        CFTimeInterval now =
            CACurrentMediaTime();

        if (now - self.startTime >
            GN_CLOSE_PROBE_DURATION) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CLOSE PROBE TIMEOUT"
            );

            [self stop];

            return;
        }

        @try {

            NSArray<UIView *> *views =
                self.containers.allObjects;

            for (UIView *view in views) {

                [self sampleContainer:view
                                 time:now];
            }

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CLOSE exception: %{public}@",
                exception.reason
            );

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

    BOOL wasRunning = self.running;

    self.running = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    self.openingContainer = nil;

    [self.states removeAllObjects];

    if (wasRunning) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] CLOSE PROBE STOPPED"
        );
    }
}

@end