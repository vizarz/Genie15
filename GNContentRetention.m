#import "GNContentRetention.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_CONTENT_RETENTION_ENABLED 1

#define GN_CR_MAX_SEARCH_DEPTH 7
#define GN_CR_MAX_SEARCH_VIEWS 96
#define GN_CR_MAX_SEARCH_ATTEMPTS 5

#define GN_CR_OVERRIDE_DURATION 0.120
#define GN_CR_REFRESH_INTERVAL 0.050

#define GN_CR_FADE_START_PROGRESS 0.085
#define GN_CR_FADE_END_PROGRESS 0.015

#define GN_CR_MAX_DURATION 1.500

#define GN_CR_LOG(...) \
    os_log(OS_LOG_DEFAULT, "[Genie15] CONTENT " __VA_ARGS__)

static NSString * const GNContentAnimationKey =
    @"com.genie15.transition.contentOpacity";

static inline CGFloat GNContentClamp(CGFloat value)
{
    return MAX(0.0, MIN(1.0, value));
}

static inline CGFloat GNContentSmooth(CGFloat value)
{
    CGFloat t = GNContentClamp(value);

    return t * t * (3.0 - 2.0 * t);
}

@interface GNContentRetention ()

@property (nonatomic, weak) UIView *container;
@property (nonatomic, weak) UIView *pageView;

@property (nonatomic, weak) CALayer *pageLayer;

@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) BOOL identified;
@property (nonatomic, assign) BOOL overrideInstalled;

@property (nonatomic, assign) CGRect targetRect;

@property (nonatomic, assign) NSUInteger visitedCount;
@property (nonatomic, assign) NSUInteger searchAttempts;
@property (nonatomic, assign) NSUInteger updateCount;
@property (nonatomic, assign) NSUInteger overrideCount;

@property (nonatomic, assign) CGFloat lastOpacity;

@property (nonatomic, assign) CFTimeInterval startTime;
@property (nonatomic, assign) CFTimeInterval lastOverrideTime;

@end

@implementation GNContentRetention

#pragma mark - Singleton

+ (instancetype)sharedInstance
{
    static GNContentRetention *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        instance = [[GNContentRetention alloc] init];
    });

    return instance;
}

#pragma mark - Geometry

- (BOOL)isValidRect:(CGRect)rect
{
    return
        isfinite(rect.origin.x) &&
        isfinite(rect.origin.y) &&
        isfinite(rect.size.width) &&
        isfinite(rect.size.height) &&
        !CGRectIsNull(rect) &&
        !CGRectIsInfinite(rect) &&
        !CGRectIsEmpty(rect);
}

#pragma mark - Presentation

- (CGFloat)displayOpacityForLayer:(CALayer *)layer
{
    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    if (!presentation) {
        return -1.0;
    }

    return presentation.opacity;
}

- (CGFloat)effectiveOpacityForLayer:(CALayer *)layer
{
    CALayer *current =
        (CALayer *)layer.presentationLayer;

    if (!current) {
        return -1.0;
    }

    CGFloat result = 1.0;

    for (NSUInteger i = 0;
         current && i < 64;
         i++) {

        if (current.hidden) {
            return 0.0;
        }

        result *= current.opacity;

        current = current.superlayer;
    }

    return result;
}

#pragma mark - Discovery

- (void)collectPageViewsInView:(UIView *)view
                         depth:(NSUInteger)depth
                       results:(NSMutableArray<UIView *> *)results
{
    if (!view ||
        depth > GN_CR_MAX_SEARCH_DEPTH ||
        self.visitedCount >= GN_CR_MAX_SEARCH_VIEWS) {
        return;
    }

    self.visitedCount++;

    Class pageClass =
        NSClassFromString(@"SBAppSwitcherPageView");

    Class containerClass =
        NSClassFromString(@"SBFluidSwitcherItemContainer");

    if (depth > 0 &&
        containerClass &&
        [view isKindOfClass:containerClass]) {

        return;
    }

    if (pageClass &&
        [view isKindOfClass:pageClass]) {

        [results addObject:view];

        return;
    }

    for (UIView *child in view.subviews) {

        [self collectPageViewsInView:child
                               depth:depth + 1
                             results:results];

        if (self.visitedCount >= GN_CR_MAX_SEARCH_VIEWS ||
            results.count > 1) {

            return;
        }
    }
}

- (BOOL)findPageView
{
    UIView *container = self.container;

    if (!container || !container.window) {
        return NO;
    }

    self.visitedCount = 0;
    self.searchAttempts++;

    NSMutableArray<UIView *> *results =
        [NSMutableArray array];

    [self collectPageViewsInView:container
                          depth:0
                        results:results];

    if (results.count != 1 ||
        self.visitedCount >= GN_CR_MAX_SEARCH_VIEWS) {

        if (self.searchAttempts == 1 ||
            self.searchAttempts == GN_CR_MAX_SEARCH_ATTEMPTS) {

            GN_CR_LOG(
                "SEARCH | matches=%lu | "
                "visited=%lu | attempt=%lu",

                (unsigned long)results.count,
                (unsigned long)self.visitedCount,
                (unsigned long)self.searchAttempts
            );
        }

        return NO;
    }

    UIView *page = results.firstObject;

    if (!page ||
        page.hidden ||
        page.window != container.window ||
        ![page isDescendantOfView:container]) {

        return NO;
    }

    CALayer *layer = page.layer;

    if ([layer animationForKey:GNContentAnimationKey]) {

        GN_CR_LOG("SKIP | existing override");

        return NO;
    }

    self.pageView = page;
    self.pageLayer = layer;
    self.identified = YES;

    CGFloat display =
        [self displayOpacityForLayer:layer];

    NSString *animations =
        [layer.animationKeys componentsJoinedByString:@","];

    GN_CR_LOG(
        "FOUND | class=%{public}@ | "
        "parent=%{public}@ | "
        "model=%.3f | display=%.3f | "
        "visited=%lu | animations=%{public}@",

        NSStringFromClass(page.class),
        NSStringFromClass(page.superview.class),
        (double)layer.opacity,
        (double)display,
        (unsigned long)self.visitedCount,
        animations.length ? animations : @"none"
    );

    return YES;
}

#pragma mark - Validation

- (BOOL)validatePage
{
    UIView *container = self.container;
    UIView *page = self.pageView;
    CALayer *layer = self.pageLayer;

    if (!container || !page || !layer) {
        return NO;
    }

    if (!container.window ||
        page.window != container.window) {

        return NO;
    }

    if (page.layer != layer) {
        return NO;
    }

    if (![page isDescendantOfView:container]) {
        return NO;
    }

    if (container.hidden ||
        page.hidden ||
        layer.hidden) {

        return NO;
    }

    Class pageClass =
        NSClassFromString(@"SBAppSwitcherPageView");

    if (!pageClass ||
        ![page isKindOfClass:pageClass]) {

        return NO;
    }

    return YES;
}

#pragma mark - Opacity curve

- (CGFloat)opacityForProgress:(CGFloat)progress
{
    CGFloat start = GN_CR_FADE_START_PROGRESS;
    CGFloat end = GN_CR_FADE_END_PROGRESS;

    if (start <= end) {
        return 1.0;
    }

    CGFloat t = (progress - end) / (start - end);

    return GNContentSmooth(t);
}

#pragma mark - Override

- (void)removeOverride
{
    CALayer *layer = self.pageLayer;

    if (self.overrideInstalled && layer) {

        @try {

            [CATransaction begin];

            @try {

                [CATransaction setDisableActions:YES];

                [layer removeAnimationForKey:
                    GNContentAnimationKey];

            } @finally {

                [CATransaction commit];
            }

        } @catch (NSException *exception) {

            GN_CR_LOG(
                "REMOVE EXCEPTION | reason=%{public}@",
                exception.reason
            );
        }
    }

    self.overrideInstalled = NO;
    self.lastOverrideTime = 0.0;
    self.lastOpacity = -1.0;
}

- (BOOL)applyOpacity:(CGFloat)opacity
{
    CALayer *layer = self.pageLayer;

    if (!layer) {
        return NO;
    }

    opacity = GNContentClamp(opacity);

    CFTimeInterval now = CACurrentMediaTime();

    BOOL opacityChanged =
        fabs(opacity - self.lastOpacity) > 0.003;

    BOOL refreshRequired =
        now - self.lastOverrideTime >=
            GN_CR_REFRESH_INTERVAL;

    BOOL animationPresent =
        [layer animationForKey:
            GNContentAnimationKey] != nil;

    if (self.overrideInstalled &&
        animationPresent &&
        !opacityChanged &&
        !refreshRequired) {

        return YES;
    }

    CABasicAnimation *animation =
        [CABasicAnimation animationWithKeyPath:@"opacity"];

    animation.fromValue = @(opacity);
    animation.toValue = @(opacity);

    animation.duration = GN_CR_OVERRIDE_DURATION;

    animation.removedOnCompletion = YES;

    animation.additive = NO;
    animation.cumulative = NO;

    animation.timingFunction =
        [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionLinear];

    [CATransaction begin];

    @try {

        [CATransaction setDisableActions:YES];

        [layer addAnimation:animation
                     forKey:GNContentAnimationKey];

        self.overrideInstalled = YES;

        self.lastOpacity = opacity;
        self.lastOverrideTime = now;

        self.overrideCount++;

    } @finally {

        [CATransaction commit];
    }

    return YES;
}

#pragma mark - Public API

- (void)beginWithContainer:(UIView *)container
                targetRect:(CGRect)targetRect
{
    [self finishWithReason:@"NEW TRANSITION"];

    if (!GN_CONTENT_RETENTION_ENABLED) {
        return;
    }

    if (!container ||
        !container.window ||
        ![self isValidRect:targetRect]) {

        return;
    }

    if (!NSClassFromString(@"SBAppSwitcherPageView")) {

        GN_CR_LOG("UNAVAILABLE | PageView class missing");

        return;
    }

    self.container = container;
    self.targetRect = targetRect;

    self.running = YES;
    self.identified = NO;
    self.overrideInstalled = NO;

    self.visitedCount = 0;
    self.searchAttempts = 0;
    self.updateCount = 0;
    self.overrideCount = 0;

    self.lastOpacity = -1.0;

    self.startTime = CACurrentMediaTime();
    self.lastOverrideTime = 0.0;

    GN_CR_LOG(
        "START | container=%{public}@ | "
        "target=%{public}@ | "
        "fadeP=%.1f%%-%.1f%%",

        NSStringFromClass(container.class),
        NSStringFromCGRect(targetRect),
        (double)(GN_CR_FADE_START_PROGRESS * 100.0),
        (double)(GN_CR_FADE_END_PROGRESS * 100.0)
    );
}

- (void)updateWithContainer:(UIView *)container
                      morph:(CGFloat)morph
                   progress:(CGFloat)progress
{
    if (!GN_CONTENT_RETENTION_ENABLED ||
        !self.running) {

        return;
    }

    @try {

        if (!container ||
            container != self.container) {

            [self finishWithReason:@"CONTAINER LOST"];

            return;
        }

        if (!isfinite(morph) ||
            !isfinite(progress)) {

            [self finishWithReason:@"INVALID PROGRESS"];

            return;
        }

        CFTimeInterval elapsed =
            CACurrentMediaTime() - self.startTime;

        if (elapsed > GN_CR_MAX_DURATION) {

            [self finishWithReason:@"TIMEOUT"];

            return;
        }

        if (!self.identified) {

            if (![self findPageView]) {

                if (self.searchAttempts >=
                    GN_CR_MAX_SEARCH_ATTEMPTS) {

                    [self finishWithReason:@"NOT FOUND"];
                }

                return;
            }
        }

        if (![self validatePage]) {

            [self finishWithReason:@"VALIDATION FAILED"];

            return;
        }

        CALayer *layer = self.pageLayer;

        CGFloat opacity =
            [self opacityForProgress:progress];

        if (![self applyOpacity:opacity]) {

            [self finishWithReason:@"APPLY FAILED"];

            return;
        }

        self.updateCount++;

        BOOL fading =
            progress <= GN_CR_FADE_START_PROGRESS;

        if (self.updateCount == 1 ||
            self.updateCount % 4 == 0 ||
            fading) {

            CGFloat display =
                [self displayOpacityForLayer:layer];

            CGFloat effective =
                [self effectiveOpacityForLayer:layer];

            GN_CR_LOG(
                "UPDATE | P=%.1f%% | "
                "morph=%.1f%% | "
                "requested=%.3f | "
                "model=%.3f | "
                "display=%.3f | "
                "effective=%.3f | "
                "updates=%lu",

                (double)(progress * 100.0),
                (double)(morph * 100.0),
                (double)opacity,
                (double)layer.opacity,
                (double)display,
                (double)effective,
                (unsigned long)self.updateCount
            );
        }

    } @catch (NSException *exception) {

        GN_CR_LOG(
            "EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self finishWithReason:@"EXCEPTION"];
    }
}

- (void)finishWithReason:(NSString *)reason
{
    BOOL wasRunning = self.running;

    BOOL found = self.identified;

    NSUInteger updates = self.updateCount;
    NSUInteger overrides = self.overrideCount;

    CFTimeInterval duration =
        wasRunning
            ? CACurrentMediaTime() - self.startTime
            : 0.0;

    self.running = NO;

    [self removeOverride];

    self.container = nil;
    self.pageView = nil;
    self.pageLayer = nil;

    self.identified = NO;

    self.targetRect = CGRectNull;

    self.visitedCount = 0;
    self.searchAttempts = 0;

    self.updateCount = 0;
    self.overrideCount = 0;

    if (wasRunning) {

        GN_CR_LOG(
            "FINISHED | reason=%{public}@ | "
            "found=%d | updates=%lu | "
            "overrides=%lu | duration=%.3fs",

            reason,
            (int)found,
            (unsigned long)updates,
            (unsigned long)overrides,
            (double)duration
        );
    }
}

@end