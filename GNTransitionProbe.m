#import "GNTransitionProbe.h"

#import <objc/runtime.h>
#import <os/log.h>
#import <math.h>

#pragma mark - Configuration

// Цветные рамки во время перехода.

#define GN_SHOW_OUTLINES YES

// Продолжительность тестового наблюдения.

#define GN_PROBE_TIMEOUT 60.0

// Частота диагностических измерений.

#define GN_PROBE_FPS 30

// Минимальный интервал между сообщениями.

#define GN_LOG_INTERVAL 0.12

// Приблизительная ширина иконки.
// Для текущего теста на iPhone 11.

#define GN_ICON_WIDTH 64.0

// Минимальное изменение размера в points.

#define GN_MOVEMENT_THRESHOLD 0.35

#pragma mark - Associated properties

static char GNProbeKey;
static char GNIdentifierKey;

static NSUInteger GNNextIdentifier = 0;

#pragma mark - Math

static inline CGFloat GNProbeClamp(CGFloat value) {

    return fmax(0.0, fmin(1.0, value));
}

#pragma mark - Private interface

@interface GNTransitionProbe ()

@property (nonatomic, weak)
    UIView *view;

@property (nonatomic, strong)
    CALayer *outline;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, assign)
    GNProbeType type;

@property (nonatomic, assign)
    NSUInteger identifier;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    CFTimeInterval lastLog;

@property (nonatomic, assign)
    CFTimeInterval lastMovement;

@property (nonatomic, assign)
    CGRect previousRect;

@property (nonatomic, assign)
    BOOL previousRectValid;

@property (nonatomic, assign)
    BOOL moving;

@property (nonatomic, assign)
    BOOL stopped;

@property (nonatomic, assign)
    NSInteger direction;

@property (nonatomic, assign)
    CGFloat lastProgress;

@property (nonatomic, assign)
    BOOL unavailableReported;

@end

@implementation GNTransitionProbe

#pragma mark - Helpers

- (NSString *)name {

    switch (self.type) {

        case GNProbeTypeZoom:
            return @"ZOOM";

        case GNProbeTypePage:
            return @"PAGE";

        case GNProbeTypeContainer:
            return @"CONTAINER";
    }

    return @"UNKNOWN";
}

- (UIColor *)color {

    switch (self.type) {

        case GNProbeTypeZoom:
            return UIColor.systemGreenColor;

        case GNProbeTypePage:
            return UIColor.systemCyanColor;

        case GNProbeTypeContainer:
            return UIColor.systemOrangeColor;
    }

    return UIColor.whiteColor;
}

- (NSString *)directionName {

    if (self.direction > 0) {

        return @"EXPANDING";
    }

    if (self.direction < 0) {

        return @"SHRINKING";
    }

    return @"MOVING";
}

#pragma mark - Installation

+ (void)attachToView:(UIView *)view
               type:(GNProbeType)type {

    if (!view || !view.window) {

        return;
    }

    GNTransitionProbe *existing =
        objc_getAssociatedObject(
            view,
            &GNProbeKey
        );

    if (existing && !existing.stopped) {

        return;
    }

    NSNumber *identifier =
        objc_getAssociatedObject(
            view,
            &GNIdentifierKey
        );

    if (!identifier) {

        identifier = @(++GNNextIdentifier);

        objc_setAssociatedObject(
            view,
            &GNIdentifierKey,
            identifier,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC
        );
    }

    GNTransitionProbe *probe =
        [[GNTransitionProbe alloc] init];

    probe.view = view;

    probe.type = type;

    probe.identifier =
        identifier.unsignedIntegerValue;

    probe.startTime = CACurrentMediaTime();

    probe.lastLog = 0;

    probe.lastMovement = 0;

    probe.previousRectValid = NO;

    probe.moving = NO;

    probe.direction = 0;

    probe.lastProgress = -1.0;

    objc_setAssociatedObject(
        view,
        &GNProbeKey,
        probe,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC
    );

    [probe start];
}

+ (void)detachFromView:(UIView *)view {

    if (!view) {

        return;
    }

    GNTransitionProbe *probe =
        objc_getAssociatedObject(
            view,
            &GNProbeKey
        );

    if (!probe) {

        return;
    }

    [probe stopWithReason:@"DETACHED"];

    objc_setAssociatedObject(
        view,
        &GNProbeKey,
        nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC
    );
}

#pragma mark - Start

- (void)start {

    UIView *view = self.view;

    if (!view.window) {

        return;
    }

    NSString *parent =
        view.superview
        ? NSStringFromClass(view.superview.class)
        : @"nil";

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu MONITORING "
        "parent=%{public}@",
        self.name,
        (unsigned long)self.identifier,
        parent
    );

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond =
        GN_PROBE_FPS;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];
}

#pragma mark - Outline

- (void)showOutline {

    if (!GN_SHOW_OUTLINES) {

        return;
    }

    UIView *view = self.view;

    if (!view) {

        return;
    }

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    if (!self.outline) {

        CALayer *outline = [CALayer layer];

        outline.name =
            @"Genie15TransitionOutline";

        outline.backgroundColor =
            UIColor.clearColor.CGColor;

        outline.borderColor =
            self.color.CGColor;

        outline.zPosition = 1000.0;

        if (self.type == GNProbeTypeContainer) {

            outline.borderWidth = 8.0;

        } else if (self.type == GNProbeTypePage) {

            outline.borderWidth = 5.0;

        } else {

            outline.borderWidth = 3.0;
        }

        outline.cornerRadius = 10.0;

        [view.layer addSublayer:outline];

        self.outline = outline;
    }

    self.outline.frame = view.bounds;

    self.outline.hidden = NO;

    [CATransaction commit];
}

- (void)hideOutline {

    if (!self.outline || self.outline.hidden) {

        return;
    }

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    self.outline.hidden = YES;

    [CATransaction commit];
}

#pragma mark - Presentation geometry

- (BOOL)getPresentationRect:(CGRect *)result {

    UIView *view = self.view;

    UIWindow *window = view.window;

    if (!view || !window) {

        return NO;
    }

    CALayer *presentation =
        view.layer.presentationLayer;

    CALayer *windowPresentation =
        window.layer.presentationLayer;

    if (!presentation ||
        !windowPresentation) {

        return NO;
    }

    CALayer *ancestor = presentation;

    while (ancestor &&
           ancestor != windowPresentation) {

        ancestor = ancestor.superlayer;
    }

    if (ancestor != windowPresentation) {

        return NO;
    }

    CGRect rect =
        [presentation convertRect:presentation.bounds
                          toLayer:windowPresentation];

    if (CGRectIsNull(rect) ||
        CGRectIsInfinite(rect) ||
        CGRectIsEmpty(rect) ||
        !isfinite(rect.origin.x) ||
        !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) ||
        !isfinite(rect.size.height)) {

        return NO;
    }

    *result = rect;

    return YES;
}

#pragma mark - Transition progress

- (CGFloat)progressForRect:(CGRect)rect
               windowWidth:(CGFloat)windowWidth {

    CGFloat width = CGRectGetWidth(rect);

    CGFloat iconWidth = GN_ICON_WIDTH;

    CGFloat range = windowWidth - iconWidth;

    if (range <= 0.0) {

        return 0.0;
    }

    return GNProbeClamp(
        (width - iconWidth) / range
    );
}

#pragma mark - Movement events

- (void)beginMovementWithRect:(CGRect)rect
                     progress:(CGFloat)progress {

    self.moving = YES;

    self.lastLog = 0;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu "
        "TRANSITION BEGIN | %{public}@ | %.1f%%",
        self.name,
        (unsigned long)self.identifier,
        self.directionName,
        progress * 100.0
    );
}

- (void)endMovementWithProgress:(CGFloat)progress {

    if (!self.moving) {

        return;
    }

    self.moving = NO;

    NSString *state;

    if (progress >= 0.995) {

        state = @"FULL WIDTH";

    } else if (progress <= 0.05) {

        state = @"ICON SIZE";

    } else {

        state = @"INTERMEDIATE";
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu "
        "MOVEMENT STOPPED | %{public}@ | %.1f%%",
        self.name,
        (unsigned long)self.identifier,
        state,
        progress * 100.0
    );
}

#pragma mark - Display link

- (void)tick:(CADisplayLink *)link {

    UIView *view = self.view;

    if (!view || !view.window) {

        [self stopWithReason:@"VIEW GONE"];

        return;
    }

    CFTimeInterval now = CACurrentMediaTime();

    CFTimeInterval elapsed =
        now - self.startTime;

    if (elapsed >= GN_PROBE_TIMEOUT) {

        [self stopWithReason:@"TIMEOUT"];

        return;
    }

    CGRect rect = CGRectZero;

    BOOL available =
        [self getPresentationRect:&rect];

    if (!available) {

        if (!self.unavailableReported) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] %{public}@ #%lu "
                "PRESENTATION UNAVAILABLE",
                self.name,
                (unsigned long)self.identifier
            );

            self.unavailableReported = YES;
        }

        [self hideOutline];

        self.previousRectValid = NO;

        return;
    }

    self.unavailableReported = NO;

    CGRect windowBounds = view.window.bounds;

    CGFloat windowWidth =
        CGRectGetWidth(windowBounds);

    if (windowWidth <= GN_ICON_WIDTH) {

        return;
    }

    // Не показываем рамки для представлений,
    // полностью находящихся за пределами экрана.

    if (!CGRectIntersectsRect(rect, windowBounds)) {

        if (self.moving) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] %{public}@ #%lu OFFSCREEN",
                self.name,
                (unsigned long)self.identifier
            );
        }

        self.moving = NO;

        self.previousRectValid = NO;

        [self hideOutline];

        return;
    }

    CGFloat progress =
        [self progressForRect:rect
                 windowWidth:windowWidth];

    self.lastProgress = progress;

    if (!self.previousRectValid) {

        self.previousRect = rect;

        self.previousRectValid = YES;

        return;
    }

    CGFloat deltaWidth =
        CGRectGetWidth(rect) -
        CGRectGetWidth(self.previousRect);

    CGFloat deltaHeight =
        CGRectGetHeight(rect) -
        CGRectGetHeight(self.previousRect);

    CGFloat deltaX =
        CGRectGetMinX(rect) -
        CGRectGetMinX(self.previousRect);

    CGFloat deltaY =
        CGRectGetMinY(rect) -
        CGRectGetMinY(self.previousRect);

    CGFloat threshold =
        GN_MOVEMENT_THRESHOLD;

    BOOL changed =
        fabs(deltaWidth) > threshold ||
        fabs(deltaHeight) > threshold ||
        fabs(deltaX) > threshold ||
        fabs(deltaY) > threshold;

    self.previousRect = rect;

    if (changed) {

        NSInteger previousDirection =
            self.direction;

        if (deltaWidth > threshold) {

            self.direction = 1;

        } else if (deltaWidth < -threshold) {

            self.direction = -1;

        } else {

            self.direction = 0;
        }

        self.lastMovement = now;

        if (!self.moving) {

            [self beginMovementWithRect:rect
                               progress:progress];

        } else if (
            previousDirection != 0 &&
            self.direction != 0 &&
            previousDirection != self.direction
        ) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] %{public}@ #%lu "
                "DIRECTION CHANGED -> %{public}@",
                self.name,
                (unsigned long)self.identifier,
                self.directionName
            );
        }

        if (progress > 0.01 &&
            progress < 0.995) {

            [self showOutline];

        } else {

            [self hideOutline];
        }

        if (now - self.lastLog >= GN_LOG_INTERVAL) {

            self.lastLog = now;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] %{public}@ #%lu "
                "%{public}@ | P=%.1f%% | "
                "x=%.1f y=%.1f w=%.1f h=%.1f",
                self.name,
                (unsigned long)self.identifier,
                self.directionName,
                progress * 100.0,
                rect.origin.x,
                rect.origin.y,
                rect.size.width,
                rect.size.height
            );
        }

    } else {

        if (self.moving &&
            now - self.lastMovement > 0.20) {

            [self endMovementWithProgress:progress];
        }

        // Во время короткой остановки пальца
        // оставляем рамку в промежуточном состоянии.

        if (progress >= 0.995 ||
            progress <= 0.01 ||
            now - self.lastMovement > 1.0) {

            [self hideOutline];
        }
    }
}

#pragma mark - Cleanup

- (void)stopWithReason:(NSString *)reason {

    if (self.stopped) {

        return;
    }

    self.stopped = YES;

    [self.displayLink invalidate];

    self.displayLink = nil;

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    [self.outline removeFromSuperlayer];

    self.outline = nil;

    [CATransaction commit];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu %{public}@ "
        "lastProgress=%.1f%%",
        self.name,
        (unsigned long)self.identifier,
        reason,
        self.lastProgress * 100.0
    );
}

@end