#import "GNTransitionProbe.h"

#import <objc/runtime.h>
#import <os/log.h>
#import <math.h>

#pragma mark - Configuration

// Показывать цветные рамки.

#define GN_SHOW_OUTLINES YES

// Логировать отображаемые координаты.

#define GN_SAMPLE_PRESENTATION YES

// Максимальное время диагностики одного подключения.

#define GN_PROBE_TIMEOUT 1.5

// Интервал между измерениями.

#define GN_SAMPLE_INTERVAL 0.10

#pragma mark - Associated properties

static char GNProbeKey;

static char GNIdentifierKey;

static NSUInteger GNNextIdentifier = 0;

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
    CFTimeInterval lastSample;

@property (nonatomic, assign)
    BOOL stopped;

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

    probe.lastSample = 0;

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

    CGRect rect =
        [view convertRect:view.bounds
                   toView:view.window];

    NSString *parent =
        view.superview
        ? NSStringFromClass(view.superview.class)
        : @"nil";

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu ATTACHED "
        "rect=%{public}@ parent=%{public}@ children=%lu",
        self.name,
        (unsigned long)self.identifier,
        NSStringFromCGRect(rect),
        parent,
        (unsigned long)view.subviews.count
    );

    NSMutableArray<NSString *> *children =
        [NSMutableArray array];

    for (UIView *child in view.subviews) {

        [children addObject:
            NSStringFromClass(child.class)];

        if (children.count >= 8) {

            break;
        }
    }

    if (children.count > 0) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] %{public}@ #%lu CHILDREN: %{public}@",
            self.name,
            (unsigned long)self.identifier,
            [children componentsJoinedByString:@", "]
        );
    }

    if (GN_SHOW_OUTLINES) {

        [self installOutline];
    }

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 30;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];
}

#pragma mark - Visual outline

- (void)installOutline {

    UIView *view = self.view;

    if (!view) {

        return;
    }

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    CALayer *outline = [CALayer layer];

    outline.name = @"Genie15DiagnosticOutline";

    outline.frame = view.bounds;

    outline.backgroundColor =
        UIColor.clearColor.CGColor;

    outline.borderColor =
        self.color.CGColor;

    outline.borderWidth = 5.0;

    outline.cornerRadius = 8.0;

    outline.opacity = 1.0;

    outline.zPosition = 1000.0;

    [view.layer addSublayer:outline];

    self.outline = outline;

    [CATransaction commit];
}

#pragma mark - Presentation layer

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

    // Оба слоя должны принадлежать
    // одному presentation-дереву.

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
        !isfinite(rect.origin.x) ||
        !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) ||
        !isfinite(rect.size.height)) {

        return NO;
    }

    *result = rect;

    return YES;
}

#pragma mark - Display Link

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

    if (self.outline &&
        !CGRectEqualToRect(
            self.outline.frame,
            view.bounds
        )) {

        [CATransaction begin];

        [CATransaction setDisableActions:YES];

        self.outline.frame = view.bounds;

        [CATransaction commit];
    }

    if (!GN_SAMPLE_PRESENTATION) {

        return;
    }

    if (now - self.lastSample <
        GN_SAMPLE_INTERVAL) {

        return;
    }

    self.lastSample = now;

    CGRect modelRect =
        [view convertRect:view.bounds
                   toView:view.window];

    CGRect presentationRect = CGRectZero;

    BOOL available =
        [self getPresentationRect:&presentationRect];

    NSString *presentationString =
        available
        ? NSStringFromCGRect(presentationRect)
        : @"unavailable";

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] %{public}@ #%lu +%.0fms "
        "MODEL=%{public}@ DISPLAY=%{public}@",
        self.name,
        (unsigned long)self.identifier,
        elapsed * 1000.0,
        NSStringFromCGRect(modelRect),
        presentationString
    );
}

#pragma mark - Cleanup

- (void)stopWithReason:(NSString *)reason {

    if (self.stopped) {

        return;
    }

    self.stopped = YES;

    CFTimeInterval elapsed =
        CACurrentMediaTime() - self.startTime;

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
        "duration=%.1fms",
        self.name,
        (unsigned long)self.identifier,
        reason,
        elapsed * 1000.0
    );
}

@end