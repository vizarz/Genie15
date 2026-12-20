#import "GNSourceIconProbe.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_PERSISTENT_ICON_ENABLED 1

#define GN_PI_MAX_SEARCH_DEPTH 10
#define GN_PI_MAX_SEARCH_VISITS 96

#define GN_PI_MAX_POSITION_ERROR 24.0
#define GN_PI_MAX_SIZE_ERROR 10.0

#define GN_PI_OVERRIDE_DURATION 0.180
#define GN_PI_REFRESH_INTERVAL 0.065

#define GN_PI_HANDOFF_INTERVAL 0.060
#define GN_PI_HANDOFF_TIMEOUT 1.200

#define GN_PI_RESTORED_OPACITY 0.995

static NSString * const GNPersistentIconAnimationKey =
    @"com.genie15.sourceIcon.visibility";

#define GN_PI_LOG(...) \
    os_log(OS_LOG_DEFAULT, "[Genie15] PERSISTICON " __VA_ARGS__)

@interface GNSourceIconProbe ()

@property (nonatomic, weak) UIView *iconView;
@property (nonatomic, weak) UIView *imageView;

@property (nonatomic, weak) UIWindow *sourceWindow;
@property (nonatomic, weak) CALayer *overrideLayer;

@property (nonatomic, assign) BOOL captured;
@property (nonatomic, assign) BOOL opened;
@property (nonatomic, assign) BOOL closing;
@property (nonatomic, assign) BOOL handoff;
@property (nonatomic, assign) BOOL overrideInstalled;

@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) NSUInteger visitedCount;
@property (nonatomic, assign) NSUInteger updateCount;
@property (nonatomic, assign) NSUInteger handoffChecks;

@property (nonatomic, assign) CGRect capturedRect;
@property (nonatomic, assign) CGRect targetRect;

@property (nonatomic, assign) CFTimeInterval closingStartTime;
@property (nonatomic, assign) CFTimeInterval handoffStartTime;
@property (nonatomic, assign) CFTimeInterval lastOverrideTime;

@property (nonatomic, assign) CGFloat lastLoggedMorph;

@end

@implementation GNSourceIconProbe

#pragma mark - Singleton

+ (instancetype)sharedInstance
{
    static GNSourceIconProbe *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        instance = [[GNSourceIconProbe alloc] init];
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

- (CGRect)screenRectForView:(UIView *)view
{
    UIWindow *window = view.window;

    if (!view || !window) {
        return CGRectNull;
    }

    CGRect rect =
        [view convertRect:view.bounds
                   toView:window];

    rect =
        [window convertRect:rect
          toCoordinateSpace:window.screen.coordinateSpace];

    if (![self isValidRect:rect]) {
        return CGRectNull;
    }

    return rect;
}

- (BOOL)rect:(CGRect)first
 matchesRect:(CGRect)second
{
    if (![self isValidRect:first] ||
        ![self isValidRect:second]) {
        return NO;
    }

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

    return
        dx <= GN_PI_MAX_POSITION_ERROR &&
        dy <= GN_PI_MAX_POSITION_ERROR &&
        dw <= GN_PI_MAX_SIZE_ERROR &&
        dh <= GN_PI_MAX_SIZE_ERROR;
}

#pragma mark - Icon discovery

- (UIView *)findIconImageInView:(UIView *)view
                         depth:(NSUInteger)depth
{
    if (!view ||
        depth > GN_PI_MAX_SEARCH_DEPTH ||
        self.visitedCount >= GN_PI_MAX_SEARCH_VISITS) {
        return nil;
    }

    self.visitedCount++;

    Class imageClass =
        NSClassFromString(@"SBIconImageView");

    if (imageClass &&
        [view isKindOfClass:imageClass]) {
        return view;
    }

    for (UIView *child in view.subviews) {

        UIView *result =
            [self findIconImageInView:child
                                depth:depth + 1];

        if (result) {
            return result;
        }
    }

    return nil;
}

#pragma mark - Validation

- (BOOL)validateSource
{
    UIView *icon = self.iconView;

    UIView *image = self.imageView;

    UIWindow *window = self.sourceWindow;

    if (!icon || !image || !window) {
        return NO;
    }

    if (icon.window != window ||
        image.window != window) {
        return NO;
    }

    if (![image isDescendantOfView:icon]) {
        return NO;
    }

    Class imageClass =
        NSClassFromString(@"SBIconImageView");

    if (!imageClass ||
        ![image isKindOfClass:imageClass]) {
        return NO;
    }

    if (icon.hidden ||
        image.hidden ||
        image.layer.hidden) {
        return NO;
    }

    if (!image.layer.contents) {
        return NO;
    }

    if (self.overrideInstalled &&
        self.overrideLayer != image.layer) {
        return NO;
    }

    CGRect currentRect =
        [self screenRectForView:image];

    if (![self rect:currentRect
        matchesRect:self.targetRect]) {
        return NO;
    }

    return YES;
}

#pragma mark - Presentation opacity

- (CGFloat)displayOpacityForLayer:(CALayer *)layer
{
    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    if (!presentation) {
        return -1.0;
    }

    return presentation.opacity;
}

#pragma mark - Override cleanup

- (void)removeOverride
{
    CALayer *layer = self.overrideLayer;

    if (self.overrideInstalled && layer) {

        @try {

            [CATransaction begin];

            @try {

                [CATransaction setDisableActions:YES];

                [layer removeAnimationForKey:
                    GNPersistentIconAnimationKey];

            } @finally {

                [CATransaction commit];
            }

        } @catch (NSException *exception) {

            GN_PI_LOG(
                "REMOVE EXCEPTION | reason=%{public}@",
                exception.reason
            );
        }
    }

    self.overrideInstalled = NO;
    self.overrideLayer = nil;

    self.lastOverrideTime = 0.0;
}

- (void)resetWithReason:(NSString *)reason
{
    BOOL wasActive =
        self.closing ||
        self.handoff ||
        self.overrideInstalled;

    self.generation++;

    [self removeOverride];

    self.captured = NO;
    self.opened = NO;
    self.closing = NO;
    self.handoff = NO;

    self.iconView = nil;
    self.imageView = nil;
    self.sourceWindow = nil;

    self.capturedRect = CGRectNull;
    self.targetRect = CGRectNull;

    if (wasActive) {

        GN_PI_LOG(
            "RELEASE | reason=%{public}@ | "
            "overrides=%lu | checks=%lu",

            reason,
            (unsigned long)self.updateCount,
            (unsigned long)self.handoffChecks
        );
    }

    self.updateCount = 0;
    self.handoffChecks = 0;

    self.lastLoggedMorph = -1.0;
}

#pragma mark - Visibility override

- (BOOL)applyVisibilityOverrideForced:(BOOL)forced
{
    UIView *image = self.imageView;

    CALayer *layer = image.layer;

    if (!image || !layer) {
        return NO;
    }

    CFTimeInterval now = CACurrentMediaTime();

    if (!forced &&
        self.overrideInstalled &&
        now - self.lastOverrideTime <
            GN_PI_REFRESH_INTERVAL &&
        [layer animationForKey:
            GNPersistentIconAnimationKey]) {

        return YES;
    }

    if (!self.overrideInstalled &&
        [layer animationForKey:
            GNPersistentIconAnimationKey]) {

        GN_PI_LOG("SKIP | existing override");

        return NO;
    }

    CABasicAnimation *animation =
        [CABasicAnimation animationWithKeyPath:@"opacity"];

    animation.fromValue = @1.0;
    animation.toValue = @1.0;

    animation.duration =
        GN_PI_OVERRIDE_DURATION;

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
                     forKey:GNPersistentIconAnimationKey];

        self.overrideLayer = layer;
        self.overrideInstalled = YES;

        self.lastOverrideTime = now;

        self.updateCount++;

    } @finally {

        [CATransaction commit];
    }

    return YES;
}

#pragma mark - Handoff

- (void)performHandoffCheck
{
    if (!self.handoff) {
        return;
    }

    @try {

        if (![self validateSource]) {

            [self resetWithReason:@"HANDOFF SOURCE LOST"];

            return;
        }

        CALayer *layer = self.imageView.layer;

        CFTimeInterval now =
            CACurrentMediaTime();

        CFTimeInterval elapsed =
            now - self.handoffStartTime;

        self.handoffChecks++;

        CGFloat model = layer.opacity;

        CGFloat display =
            [self displayOpacityForLayer:layer];

        if (model >= GN_PI_RESTORED_OPACITY) {

            GN_PI_LOG(
                "SYSTEM RESTORED | "
                "elapsed=%.3fs | "
                "model=%.3f | display=%.3f",

                (double)elapsed,
                (double)model,
                (double)display
            );

            [self resetWithReason:@"SYSTEM RESTORED"];

            return;
        }

        if (elapsed >= GN_PI_HANDOFF_TIMEOUT) {

            GN_PI_LOG(
                "HANDOFF TIMEOUT | "
                "elapsed=%.3fs | "
                "model=%.3f | display=%.3f",

                (double)elapsed,
                (double)model,
                (double)display
            );

            [self resetWithReason:@"HANDOFF TIMEOUT"];

            return;
        }

        if (model > 0.01) {

            GN_PI_LOG(
                "SYSTEM CHANGING | model=%.3f",
                (double)model
            );

            [self resetWithReason:@"SYSTEM CHANGING"];

            return;
        }

        if (![self applyVisibilityOverrideForced:NO]) {

            [self resetWithReason:@"HANDOFF APPLY FAILED"];

            return;
        }

        if (self.handoffChecks == 1 ||
            self.handoffChecks % 3 == 0) {

            GN_PI_LOG(
                "HANDOFF | elapsed=%.3fs | "
                "model=%.3f | display=%.3f | "
                "checks=%lu",

                (double)elapsed,
                (double)model,
                (double)display,
                (unsigned long)self.handoffChecks
            );
        }

        [self scheduleHandoffCheck];

    } @catch (NSException *exception) {

        GN_PI_LOG(
            "HANDOFF EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self resetWithReason:@"HANDOFF EXCEPTION"];
    }
}

- (void)scheduleHandoffCheck
{
    NSUInteger generation = self.generation;

    __weak typeof(self) weakSelf = self;

    dispatch_after(
        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(
                GN_PI_HANDOFF_INTERVAL *
                NSEC_PER_SEC
            )
        ),

        dispatch_get_main_queue(),

        ^{

            __strong typeof(weakSelf) strongSelf =
                weakSelf;

            if (!strongSelf ||
                !strongSelf.handoff ||
                strongSelf.generation != generation) {
                return;
            }

            [strongSelf performHandoffCheck];
        }
    );
}

- (void)beginHandoff
{
    self.closing = NO;
    self.handoff = YES;

    self.generation++;

    self.handoffStartTime =
        CACurrentMediaTime();

    self.handoffChecks = 0;

    GN_PI_LOG(
        "HANDOFF START | timeout=%.3fs",
        (double)GN_PI_HANDOFF_TIMEOUT
    );

    [self performHandoffCheck];
}

#pragma mark - Public API

- (void)captureIconView:(UIView *)iconView
{
    [self resetWithReason:@"NEW CAPTURE"];

    if (!GN_PERSISTENT_ICON_ENABLED) {
        return;
    }

    if (!iconView || !iconView.window) {
        return;
    }

    @try {

        self.visitedCount = 0;

        UIView *image =
            [self findIconImageInView:iconView
                                depth:0];

        if (!image ||
            !image.window ||
            image.hidden ||
            !image.layer.contents) {

            GN_PI_LOG("CAPTURE FAILED | image unavailable");

            return;
        }

        CGRect rect =
            [self screenRectForView:image];

        if (![self isValidRect:rect]) {

            GN_PI_LOG("CAPTURE FAILED | invalid rect");

            return;
        }

        if (image.layer.opacity < 0.95) {

            GN_PI_LOG(
                "CAPTURE SKIPPED | opacity=%.3f",
                (double)image.layer.opacity
            );

            return;
        }

        self.iconView = iconView;
        self.imageView = image;

        self.sourceWindow = iconView.window;

        self.capturedRect = rect;

        self.captured = YES;

        GN_PI_LOG(
            "CAPTURED | icon=%{public}@ | "
            "image=%{public}@ | "
            "rect=%{public}@ | "
            "opacity=%.3f",

            NSStringFromClass(iconView.class),
            NSStringFromClass(image.class),
            NSStringFromCGRect(rect),
            (double)image.layer.opacity
        );

    } @catch (NSException *exception) {

        GN_PI_LOG(
            "CAPTURE EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self resetWithReason:@"CAPTURE EXCEPTION"];
    }
}

- (void)openingFinished
{
    if (!GN_PERSISTENT_ICON_ENABLED ||
        !self.captured) {
        return;
    }

    self.opened = YES;

    GN_PI_LOG(
        "OPENED | alive=%d | model=%.3f",

        (int)(self.imageView != nil),
        (double)self.imageView.layer.opacity
    );
}

- (void)beginClosingWithTargetRect:(CGRect)targetRect
{
    if (!GN_PERSISTENT_ICON_ENABLED ||
        !self.captured ||
        !self.opened ||
        self.closing ||
        self.handoff) {
        return;
    }

    @try {

        if (![self rect:self.capturedRect
            matchesRect:targetRect]) {

            GN_PI_LOG(
                "SKIP | target mismatch | "
                "captured=%{public}@ | "
                "target=%{public}@",

                NSStringFromCGRect(self.capturedRect),
                NSStringFromCGRect(targetRect)
            );

            return;
        }

        self.targetRect = targetRect;

        if (![self validateSource]) {

            GN_PI_LOG("SKIP | source validation failed");

            return;
        }

        CALayer *layer = self.imageView.layer;

        CGFloat model = layer.opacity;

        CGFloat display =
            [self displayOpacityForLayer:layer];

        if (model > 0.01) {

            GN_PI_LOG(
                "SKIP | source already visible | "
                "model=%.3f | display=%.3f",

                (double)model,
                (double)display
            );

            return;
        }

        self.generation++;

        self.closing = YES;

        self.closingStartTime =
            CACurrentMediaTime();

        self.updateCount = 0;
        self.handoffChecks = 0;

        self.lastLoggedMorph = -1.0;

        GN_PI_LOG(
            "START | icon=%{public}@ | "
            "model=%.3f | display=%.3f | "
            "target=%{public}@",

            NSStringFromClass(self.iconView.class),
            (double)model,
            (double)display,
            NSStringFromCGRect(targetRect)
        );

        if (![self applyVisibilityOverrideForced:YES]) {

            [self resetWithReason:@"INITIAL APPLY FAILED"];

            return;
        }

        GN_PI_LOG(
            "OVERRIDE INSTALLED | "
            "requested=1.000 | duration=%.3fs",

            (double)GN_PI_OVERRIDE_DURATION
        );

    } @catch (NSException *exception) {

        GN_PI_LOG(
            "START EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self resetWithReason:@"START EXCEPTION"];
    }
}

- (void)inspectClosingMorph:(CGFloat)morph
{
    if (!GN_PERSISTENT_ICON_ENABLED ||
        !self.closing ||
        !isfinite(morph)) {
        return;
    }

    @try {

        if (![self validateSource]) {

            [self resetWithReason:@"SOURCE LOST"];

            return;
        }

        CALayer *layer = self.imageView.layer;

        if (layer.opacity > 0.01) {

            [self resetWithReason:@"SYSTEM TOOK CONTROL"];

            return;
        }

        if (![self applyVisibilityOverrideForced:NO]) {

            [self resetWithReason:@"APPLY FAILED"];

            return;
        }

        if (self.lastLoggedMorph < 0.0 ||
            morph - self.lastLoggedMorph >= 0.20) {

            self.lastLoggedMorph = morph;

            CGFloat display =
                [self displayOpacityForLayer:layer];

            GN_PI_LOG(
                "UPDATE | morph=%.1f%% | "
                "requested=1.000 | "
                "model=%.3f | display=%.3f | "
                "overrides=%lu",

                (double)(morph * 100.0),
                (double)layer.opacity,
                (double)display,
                (unsigned long)self.updateCount
            );
        }

    } @catch (NSException *exception) {

        GN_PI_LOG(
            "UPDATE EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self resetWithReason:@"UPDATE EXCEPTION"];
    }
}

- (void)finishClosingWithReason:(NSString *)reason
{
    if (!GN_PERSISTENT_ICON_ENABLED ||
        !self.closing) {
        return;
    }

    @try {

        CFTimeInterval duration =
            CACurrentMediaTime() -
            self.closingStartTime;

        GN_PI_LOG(
            "CLOSE FINISHED | "
            "reason=%{public}@ | "
            "duration=%.3fs | "
            "overrides=%lu",

            reason,
            (double)duration,
            (unsigned long)self.updateCount
        );

        if ([reason isEqualToString:@"CLOSED"] &&
            self.overrideInstalled) {

            [self beginHandoff];

            return;
        }

        if ([reason isEqualToString:@"CANCELLED"] ||
            [reason isEqualToString:@"REVERSED"]) {

            self.generation++;

            [self removeOverride];

            self.closing = NO;
            self.handoff = NO;

            GN_PI_LOG(
                "CANCELLED | source retained for retry"
            );

            return;
        }

        [self resetWithReason:
            reason ?: @"UNKNOWN"];

    } @catch (NSException *exception) {

        GN_PI_LOG(
            "FINISH EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self resetWithReason:@"FINISH EXCEPTION"];
    }
}

@end