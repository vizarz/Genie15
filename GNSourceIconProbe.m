#import "GNSourceIconProbe.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_SOURCE_ICON_ENABLED 1

#define GN_SOURCE_MAX_DEPTH 10
#define GN_SOURCE_MAX_VISITED 96
#define GN_SOURCE_MAX_PARENTS 12

#define GN_SOURCE_LOG(...) \
    os_log(OS_LOG_DEFAULT, "[Genie15] SOURCEICON " __VA_ARGS__)

@interface GNSourceIconProbe ()

@property (nonatomic, weak) UIView *iconView;
@property (nonatomic, weak) UIView *imageView;

@property (nonatomic, assign) BOOL captured;
@property (nonatomic, assign) BOOL closing;

@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) NSUInteger stageIndex;
@property (nonatomic, assign) NSUInteger visitedCount;

@property (nonatomic, assign) CFTimeInterval captureTime;
@property (nonatomic, assign) CFTimeInterval closingTime;

@property (nonatomic, assign) CGRect targetRect;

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

#pragma mark - Icon discovery

- (UIView *)findIconImageInView:(UIView *)view
                         depth:(NSUInteger)depth
{
    if (!view ||
        depth > GN_SOURCE_MAX_DEPTH ||
        self.visitedCount >= GN_SOURCE_MAX_VISITED) {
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

- (NSString *)modelRectForView:(UIView *)view
{
    UIWindow *window = view.window;

    if (!view || !window) {
        return @"unavailable";
    }

    CGRect rect =
        [view convertRect:view.bounds
                   toView:window];

    rect =
        [window convertRect:rect
          toCoordinateSpace:window.screen.coordinateSpace];

    if (![self isValidRect:rect]) {
        return @"invalid";
    }

    return NSStringFromCGRect(rect);
}

- (NSString *)presentationRectForView:(UIView *)view
{
    UIWindow *window = view.window;

    if (!view || !window) {
        return @"unavailable";
    }

    CALayer *presentation =
        (CALayer *)view.layer.presentationLayer;

    CALayer *windowPresentation =
        (CALayer *)window.layer.presentationLayer;

    if (!presentation || !windowPresentation) {
        return @"unavailable";
    }

    CALayer *current = presentation;

    BOOL connected = NO;

    for (NSUInteger i = 0;
         current && i < 128;
         i++) {

        if (current == windowPresentation) {
            connected = YES;
            break;
        }

        current = current.superlayer;
    }

    if (!connected) {
        return @"disconnected";
    }

    CGRect rect =
        [presentation convertRect:presentation.bounds
                          toLayer:windowPresentation];

    rect =
        [window convertRect:rect
          toCoordinateSpace:window.screen.coordinateSpace];

    if (![self isValidRect:rect]) {
        return @"invalid";
    }

    return NSStringFromCGRect(rect);
}

#pragma mark - Visibility

- (CGFloat)effectivePresentationOpacityForLayer:(CALayer *)layer
{
    CALayer *current =
        (CALayer *)layer.presentationLayer;

    if (!current) {
        return -1.0;
    }

    CGFloat opacity = 1.0;

    for (NSUInteger i = 0;
         current && i < 128;
         i++) {

        if (current.hidden) {
            return 0.0;
        }

        opacity *= current.opacity;

        current = current.superlayer;
    }

    return opacity;
}

- (NSString *)animationKeysForLayer:(CALayer *)layer
{
    NSArray<NSString *> *keys = layer.animationKeys;

    if (keys.count == 0) {
        return @"none";
    }

    NSUInteger count = MIN((NSUInteger)8, keys.count);

    NSArray<NSString *> *limited =
        [keys subarrayWithRange:NSMakeRange(0, count)];

    return [limited componentsJoinedByString:@","];
}

#pragma mark - View report

- (void)reportView:(UIView *)view
              role:(NSString *)role
             stage:(NSString *)stage
{
    if (!view) {

        GN_SOURCE_LOG(
            "VIEW | stage=%{public}@ | "
            "role=%{public}@ | LOST",
            stage,
            role
        );

        return;
    }

    CALayer *layer = view.layer;

    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    CGFloat displayOpacity =
        presentation ? presentation.opacity : -1.0;

    NSInteger displayHidden =
        presentation ? (NSInteger)presentation.hidden : -1;

    CGFloat effective =
        [self effectivePresentationOpacityForLayer:layer];

    NSString *modelRect =
        [self modelRectForView:view];

    NSString *displayRect =
        [self presentationRectForView:view];

    NSString *animations =
        [self animationKeysForLayer:layer];

    NSString *className =
        NSStringFromClass(view.class);

    GN_SOURCE_LOG(
        "VIEW | stage=%{public}@ | "
        "role=%{public}@ | "
        "class=%{public}@ | "
        "attached=%d | "
        "hidden=%d/%ld | "
        "alpha=%.3f | "
        "model=%.3f | "
        "display=%.3f | "
        "effective=%.3f | "
        "contents=%d | "
        "mask=%d | "
        "children=%lu",

        stage,
        role,
        className,
        (int)(view.window != nil),
        (int)layer.hidden,
        (long)displayHidden,
        (double)view.alpha,
        (double)layer.opacity,
        (double)displayOpacity,
        (double)effective,
        (int)(layer.contents != nil),
        (int)(layer.mask != nil),
        (unsigned long)layer.sublayers.count
    );

    GN_SOURCE_LOG(
        "GEOMETRY | stage=%{public}@ | "
        "role=%{public}@ | "
        "model=%{public}@ | "
        "display=%{public}@ | "
        "animations=%{public}@",

        stage,
        role,
        modelRect,
        displayRect,
        animations
    );
}

#pragma mark - Parent layer inspection

- (void)reportParentsOfView:(UIView *)view
                      stage:(NSString *)stage
{
    if (!view) {
        return;
    }

    CALayer *current = view.layer.superlayer;

    for (NSUInteger i = 0;
         current && i < GN_SOURCE_MAX_PARENTS;
         i++) {

        CALayer *presentation =
            (CALayer *)current.presentationLayer;

        CGFloat display =
            presentation ? presentation.opacity : -1.0;

        NSInteger displayHidden =
            presentation ? (NSInteger)presentation.hidden : -1;

        id owner = current.delegate;

        NSString *ownerClass =
            owner ? NSStringFromClass([owner class]) : @"none";

        NSString *layerClass =
            NSStringFromClass(current.class);

        NSString *animations =
            [self animationKeysForLayer:current];

        GN_SOURCE_LOG(
            "PARENT | stage=%{public}@ | "
            "depth=%lu | "
            "owner=%{public}@ | "
            "layer=%{public}@ | "
            "hidden=%d/%ld | "
            "model=%.3f | "
            "display=%.3f | "
            "mask=%d | "
            "clip=%d | "
            "animations=%{public}@",

            stage,
            (unsigned long)(i + 1),
            ownerClass,
            layerClass,
            (int)current.hidden,
            (long)displayHidden,
            (double)current.opacity,
            (double)display,
            (int)(current.mask != nil),
            (int)current.masksToBounds,
            animations
        );

        current = current.superlayer;
    }
}

#pragma mark - Child layer inspection

- (void)reportChildrenOfView:(UIView *)view
                       stage:(NSString *)stage
{
    if (!view) {
        return;
    }

    NSArray<CALayer *> *children =
        [view.layer.sublayers copy];

    NSUInteger count =
        MIN((NSUInteger)12, children.count);

    for (NSUInteger i = 0; i < count; i++) {

        CALayer *layer = children[i];

        CALayer *presentation =
            (CALayer *)layer.presentationLayer;

        id owner = layer.delegate;

        NSString *ownerClass =
            owner ? NSStringFromClass([owner class]) : @"none";

        CGFloat display =
            presentation ? presentation.opacity : -1.0;

        NSInteger displayHidden =
            presentation ? (NSInteger)presentation.hidden : -1;

        GN_SOURCE_LOG(
            "CHILD | stage=%{public}@ | "
            "index=%lu | "
            "owner=%{public}@ | "
            "layer=%{public}@ | "
            "hidden=%d/%ld | "
            "model=%.3f | "
            "display=%.3f | "
            "contents=%d | "
            "mask=%d | "
            "children=%lu",

            stage,
            (unsigned long)i,
            ownerClass,
            NSStringFromClass(layer.class),
            (int)layer.hidden,
            (long)displayHidden,
            (double)layer.opacity,
            (double)display,
            (int)(layer.contents != nil),
            (int)(layer.mask != nil),
            (unsigned long)layer.sublayers.count
        );
    }
}

#pragma mark - Sampling

- (void)sampleStage:(NSString *)stage
             detail:(BOOL)detail
{
    if (!GN_SOURCE_ICON_ENABLED ||
        !self.captured) {
        return;
    }

    @try {

        CFTimeInterval now = CACurrentMediaTime();

        UIView *icon = self.iconView;
        UIView *image = self.imageView;

        GN_SOURCE_LOG(
            "SAMPLE | stage=%{public}@ | "
            "sinceCapture=%.3fs | "
            "iconAlive=%d | "
            "imageAlive=%d",

            stage,
            (double)(now - self.captureTime),
            (int)(icon != nil),
            (int)(image != nil)
        );

        [self reportView:icon
                    role:@"ICON"
                   stage:stage];

        [self reportView:image
                    role:@"IMAGE"
                   stage:stage];

        if (detail) {

            UIView *source = image ?: icon;

            [self reportParentsOfView:source
                                stage:stage];

            [self reportChildrenOfView:source
                                 stage:stage];
        }

        CFTimeInterval cost =
            CACurrentMediaTime() - now;

        GN_SOURCE_LOG(
            "SAMPLE END | stage=%{public}@ | "
            "cost=%.3fms",

            stage,
            (double)(cost * 1000.0)
        );

    } @catch (NSException *exception) {

        GN_SOURCE_LOG(
            "EXCEPTION | stage=%{public}@ | "
            "reason=%{public}@",

            stage,
            exception.reason
        );
    }
}

#pragma mark - Delayed samples

- (void)scheduleSample:(NSString *)stage
                 delay:(NSTimeInterval)delay
                detail:(BOOL)detail
{
    NSUInteger generation = self.generation;

    __weak typeof(self) weakSelf = self;

    dispatch_after(
        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(delay * NSEC_PER_SEC)
        ),
        dispatch_get_main_queue(),
        ^{

            __strong typeof(weakSelf) strongSelf =
                weakSelf;

            if (!strongSelf ||
                strongSelf.generation != generation ||
                !strongSelf.captured) {
                return;
            }

            [strongSelf sampleStage:stage
                              detail:detail];
        }
    );
}

#pragma mark - Public API

- (void)captureIconView:(UIView *)iconView
{
    if (!GN_SOURCE_ICON_ENABLED) {
        return;
    }

    self.generation++;

    self.captured = NO;
    self.closing = NO;

    self.iconView = nil;
    self.imageView = nil;

    self.stageIndex = 0;
    self.visitedCount = 0;

    if (!iconView || !iconView.window) {
        return;
    }

    @try {

        self.iconView = iconView;

        self.imageView =
            [self findIconImageInView:iconView
                                depth:0];

        self.captureTime = CACurrentMediaTime();

        self.captured = YES;

        NSString *imageClass =
            self.imageView
                ? NSStringFromClass(self.imageView.class)
                : @"NOT FOUND";

        GN_SOURCE_LOG(
            "CAPTURED | "
            "icon=%{public}@ | "
            "image=%{public}@ | "
            "visited=%lu",

            NSStringFromClass(iconView.class),
            imageClass,
            (unsigned long)self.visitedCount
        );

        [self sampleStage:@"CAPTURE"
                   detail:YES];

        [self scheduleSample:@"OPEN_100MS"
                       delay:0.100
                      detail:NO];

        [self scheduleSample:@"OPEN_250MS"
                       delay:0.250
                      detail:NO];

    } @catch (NSException *exception) {

        self.captured = NO;

        GN_SOURCE_LOG(
            "CAPTURE EXCEPTION | "
            "reason=%{public}@",

            exception.reason
        );
    }
}

- (void)openingFinished
{
    if (!GN_SOURCE_ICON_ENABLED ||
        !self.captured) {
        return;
    }

    [self sampleStage:@"OPENED"
               detail:NO];
}

- (void)beginClosingWithTargetRect:(CGRect)targetRect
{
    if (!GN_SOURCE_ICON_ENABLED ||
        !self.captured) {
        return;
    }

    self.generation++;

    self.closing = YES;

    self.closingTime = CACurrentMediaTime();

    self.stageIndex = 0;

    self.targetRect = targetRect;

    GN_SOURCE_LOG(
        "CLOSE START | "
        "target=%{public}@",

        NSStringFromCGRect(targetRect)
    );

    [self sampleStage:@"CLOSE_START"
               detail:NO];
}

- (void)inspectClosingMorph:(CGFloat)morph
{
    if (!GN_SOURCE_ICON_ENABLED ||
        !self.captured ||
        !self.closing ||
        !isfinite(morph)) {
        return;
    }

    static const CGFloat thresholds[] = {
        0.25,
        0.50,
        0.75,
        0.90
    };

    static NSString * const stages[] = {
        @"CLOSE_25",
        @"CLOSE_50",
        @"CLOSE_75",
        @"CLOSE_90"
    };

    const NSUInteger count =
        sizeof(thresholds) / sizeof(thresholds[0]);

    if (self.stageIndex >= count) {
        return;
    }

    if (morph < thresholds[self.stageIndex]) {
        return;
    }

    NSUInteger selected = self.stageIndex;

    while (selected + 1 < count &&
           morph >= thresholds[selected + 1]) {
        selected++;
    }

    self.stageIndex = selected + 1;

    NSString *stage = stages[selected];

    BOOL detail =
        selected == 1 ||
        selected == 3;

    GN_SOURCE_LOG(
        "MORPH | stage=%{public}@ | "
        "actual=%.1f%%",

        stage,
        (double)(morph * 100.0)
    );

    [self sampleStage:stage
               detail:detail];
}

- (void)finishClosingWithReason:(NSString *)reason
{
    if (!GN_SOURCE_ICON_ENABLED ||
        !self.captured ||
        !self.closing) {
        return;
    }

    self.closing = NO;

    self.generation++;

    CFTimeInterval duration =
        CACurrentMediaTime() - self.closingTime;

    GN_SOURCE_LOG(
        "CLOSE FINISHED | "
        "reason=%{public}@ | "
        "duration=%.3fs",

        reason,
        (double)duration
    );

    [self sampleStage:@"CLOSE_END"
               detail:NO];

    [self scheduleSample:@"AFTER_100MS"
                   delay:0.100
                  detail:NO];

    [self scheduleSample:@"AFTER_300MS"
                   delay:0.300
                  detail:YES];

    [self scheduleSample:@"AFTER_600MS"
                   delay:0.600
                  detail:NO];
}

@end