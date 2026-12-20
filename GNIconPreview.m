#import "GNIconPreview.h"
#import "GNGenieAnimator.h"
#import "GNMeshAnimator.h"
#import "GNNativeMesh.h"
#import "GNSystemAnimator.h"
#import "GNSourceIconProbe.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

@interface GNIconPreview () <UIGestureRecognizerDelegate>

@property (nonatomic, weak)
    UIView *hostView;

@property (nonatomic, strong)
    UITapGestureRecognizer *gesture;

@property (nonatomic, strong)
    id animator;

@property (nonatomic, assign)
    NSInteger previewMode;

@property (nonatomic, assign)
    BOOL useMesh;

@property (nonatomic, strong)
    UIView *overlay;

@property (nonatomic, strong)
    UIImageView *cardView;

@property (nonatomic, assign)
    BOOL busy;

@property (nonatomic, assign)
    GNAnimationStyle nextStyle;

@property (nonatomic, assign)
    NSUInteger generation;

@end

@implementation GNIconPreview

#pragma mark - Singleton

+ (instancetype)sharedInstance {

    static GNIconPreview *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        instance = [[GNIconPreview alloc] init];

    });

    return instance;
}

- (instancetype)init {

    self = [super init];

    if (self) {

        _busy = NO;

        _nextStyle = GNAnimationStyleMacOS;
    }

    return self;
}

#pragma mark - Installation

- (void)installInView:(UIView *)view {

    if (!view) {

        return;
    }

    if (self.hostView == view &&
        self.gesture.view == view) {

        return;
    }

    [self remove];

    self.hostView = view;

    self.gesture =
        [[UITapGestureRecognizer alloc]
            initWithTarget:self
                    action:@selector(handleGesture:)];

    self.gesture.numberOfTouchesRequired = 2;

    self.gesture.numberOfTapsRequired = 2;

    self.gesture.cancelsTouchesInView = NO;

    self.gesture.delaysTouchesBegan = NO;

    self.gesture.delaysTouchesEnded = NO;

    self.gesture.delegate = self;

    [view addGestureRecognizer:self.gesture];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Icon preview installed"
    );
}

- (void)remove {

    self.generation++;

    if (self.gesture.view) {

        [self.gesture.view
            removeGestureRecognizer:self.gesture];
    }

    self.gesture = nil;

    [self.animator cancel];

    self.animator = nil;

    [self.overlay removeFromSuperview];

    self.overlay = nil;

    self.cardView = nil;

    self.hostView = nil;

    self.busy = NO;
}

#pragma mark - Gesture delegate

- (BOOL)gestureRecognizer:
    (UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
    (UIGestureRecognizer *)otherGestureRecognizer {

    return YES;
}

#pragma mark - Icon detection

- (void)collectIconsFromView:(UIView *)view
                     result:(NSMutableArray<UIView *> *)result
                  iconClass:(Class)iconClass {

    if (!view ||
        view.hidden ||
        view.alpha < 0.1 ||
        !view.window) {

        return;
    }

    if (view == self.overlay) {

        return;
    }

    if ([view isKindOfClass:iconClass]) {

        [result addObject:view];

        return;
    }

    for (UIView *subview in view.subviews) {

        [self collectIconsFromView:subview
                            result:result
                         iconClass:iconClass];
    }
}

- (UIView *)nearestIconToPoint:(CGPoint)point {

    UIView *host = self.hostView;

    if (!host.window) {

        return nil;
    }

    Class iconClass =
        NSClassFromString(@"SBIconView");

    if (!iconClass) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SBIconView unavailable"
        );

        return nil;
    }

    NSMutableArray<UIView *> *icons =
        [NSMutableArray array];

    [self collectIconsFromView:host
                        result:icons
                     iconClass:iconClass];

    UIView *nearest = nil;

    CGFloat nearestDistance = CGFLOAT_MAX;

    NSInteger visibleCount = 0;

    for (UIView *icon in icons) {

        CGRect rect =
            [icon convertRect:icon.bounds
                       toView:host];

        if (CGRectIsEmpty(rect)) {

            continue;
        }

        CGPoint center = CGPointMake(
            CGRectGetMidX(rect),
            CGRectGetMidY(rect)
        );

        if (!CGRectContainsPoint(host.bounds, center)) {

            continue;
        }

        if (CGRectGetWidth(rect) < 24.0 ||
            CGRectGetHeight(rect) < 24.0) {

            continue;
        }

        visibleCount++;

        CGFloat dx = center.x - point.x;

        CGFloat dy = center.y - point.y;

        CGFloat distance = hypot(dx, dy);

        if (distance < nearestDistance) {

            nearestDistance = distance;

            nearest = icon;
        }
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Icon candidates: %lu, visible: %ld",
        (unsigned long)icons.count,
        (long)visibleCount
    );

    return nearest;
}

#pragma mark - Icon geometry

- (CGRect)targetRectForIcon:(UIView *)icon {

    UIView *host = self.hostView;

    CGRect iconRect =
        [icon convertRect:icon.bounds
                   toView:host];

    // SBIconView может содержать не только картинку,
    // но и подпись приложения.

    Class imageClass =
        NSClassFromString(@"SBIconImageView");

    if (imageClass) {

        UIView *imageView =
            [self findImageViewInView:icon
                            imageClass:imageClass];

        if (imageView &&
            !imageView.hidden &&
            !CGRectIsEmpty(imageView.bounds)) {

            CGRect imageRect =
                [imageView convertRect:imageView.bounds
                                toView:host];

            if (CGRectGetWidth(imageRect) >= 24.0 &&
                CGRectGetHeight(imageRect) >= 24.0) {

                os_log(
                    OS_LOG_DEFAULT,
                    "[Genie15] Using actual icon image bounds"
                );

                return imageRect;
            }
        }
    }

    // Запасной вариант, если SBIconImageView
    // отсутствует или имеет другую структуру.

    CGFloat size = MIN(
        60.0,
        MIN(
            CGRectGetWidth(iconRect),
            CGRectGetHeight(iconRect)
        )
    );

    CGFloat x =
        CGRectGetMidX(iconRect) - size * 0.5;

    CGFloat y =
        CGRectGetMinY(iconRect);

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Using estimated icon bounds"
    );

    return CGRectMake(x, y, size, size);
}

- (UIView *)findImageViewInView:(UIView *)view
                     imageClass:(Class)imageClass {

    if ([view isKindOfClass:imageClass]) {

        return view;
    }

    for (UIView *subview in view.subviews) {

        UIView *result =
            [self findImageViewInView:subview
                           imageClass:imageClass];

        if (result) {

            return result;
        }
    }

    return nil;
}

#pragma mark - System transition experiment

- (void)handleGesture:(UITapGestureRecognizer *)gesture {

    if (gesture.state !=
        UIGestureRecognizerStateRecognized) {

        return;
    }

    if (self.busy ||
        !self.hostView.window ||
        [GNNativeMesh isRunning]) {

        return;
    }

    CGPoint point =
        [gesture locationInView:self.hostView];

    UIView *icon =
        [self nearestIconToPoint:point];

    if (!icon) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM no icon found"
        );

        return;
    }

    CGRect targetRect =
        [self targetRectForIcon:icon];

    if (CGRectIsEmpty(targetRect)) {

        return;
    }

    // Первый тест настоящего приложения
    // проводим с выраженным macOS Style.

    GNAnimationStyle style =
        GNAnimationStyleMacOS;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] SYSTEM selected icon: %{public}@",
        NSStringFromCGRect(targetRect)
    );

    [[GNSystemAnimator sharedInstance]
        armWithTargetRect:targetRect
                fromView:self.hostView
                   style:style];
}

#pragma mark - Preview animation

- (void)startPreviewWithTarget:(CGRect)target
                         style:(GNAnimationStyle)style {

    UIView *host = self.hostView;

    if (!host.window || self.busy) {

        return;
    }

    self.busy = YES;

    NSUInteger generation = ++self.generation;

    BOOL macStyle =
        style == GNAnimationStyleMacOS;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Preview style: %{public}@",
        macStyle ? @"macOS" : @"iOS"
    );

    self.overlay =
        [[UIView alloc] initWithFrame:host.bounds];

    self.overlay.backgroundColor = UIColor.clearColor;

    self.overlay.userInteractionEnabled = NO;

    self.overlay.clipsToBounds = YES;

    self.overlay.autoresizingMask =
        UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;

    [host addSubview:self.overlay];

    CGRect overlayTarget =
        [host convertRect:target
                   toView:self.overlay];

    CGFloat width =
        CGRectGetWidth(self.overlay.bounds);

    CGFloat height =
        CGRectGetHeight(self.overlay.bounds);

    CGRect source = CGRectMake(
        12.0,
        38.0,
        width - 24.0,
        height - 76.0
    );

    UIImage *image =
        [GNGenieAnimator
            demoImageWithSize:source.size
                        style:style];

    self.cardView =
        [[UIImageView alloc] initWithImage:image];

    self.cardView.frame = source;

    self.cardView.hidden = YES;

    self.cardView.userInteractionEnabled = NO;

    [self.overlay addSubview:self.cardView];

    if (self.useMesh) {

    GNMeshAnimator *mesh =
        [[GNMeshAnimator alloc] init];

    mesh.style = style;

    mesh.columns = 8;

    mesh.rows = 32;

    mesh.duration =
        macStyle ? 1.1 : 0.7;

    self.animator = mesh;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Mesh renderer selected"
    );

} else {

    GNGenieAnimator *classic =
        [[GNGenieAnimator alloc] init];

    classic.style = style;

    classic.stripCount = 64;

    classic.duration =
        macStyle ? 1.1 : 0.7;

    self.animator = classic;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Classic renderer selected"
    );
}

    __weak GNIconPreview *weakSelf = self;

    // Открытие тестовой карточки.

    [self.animator animateImage:image
                         inView:self.overlay
                       fromRect:source
                         toRect:overlayTarget
                        reverse:YES
                     completion:^{

        GNIconPreview *strongSelf = weakSelf;

        if (!strongSelf ||
            strongSelf.generation != generation) {

            return;
        }

        strongSelf.cardView.hidden = NO;

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Opening completed"
        );

        dispatch_after(

            dispatch_time(
                DISPATCH_TIME_NOW,
                (int64_t)(0.65 * NSEC_PER_SEC)
            ),

            dispatch_get_main_queue(),

            ^{

                GNIconPreview *preview = weakSelf;

                if (!preview ||
                    preview.generation != generation) {

                    return;
                }

                if (!preview.overlay.window) {

                    [preview finishPreview];

                    return;
                }

                preview.cardView.hidden = YES;

                // Закрытие тестовой карточки.

                [preview.animator
                    animateImage:image
                          inView:preview.overlay
                        fromRect:source
                          toRect:overlayTarget
                         reverse:NO
                      completion:^{

                    GNIconPreview *current = weakSelf;

                    if (!current ||
                        current.generation != generation) {

                        return;
                    }

                    [current finishPreview];

                }];
            }
        );
    }];
}

#pragma mark - Cleanup

- (void)finishPreview {

    [self.animator cancel];

    self.animator = nil;

    [self.overlay removeFromSuperview];

    self.overlay = nil;

    self.cardView = nil;

    self.busy = NO;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Icon preview completed"
    );
}
#pragma mark - Automatic application opening

- (void)prepareAutomaticModeInView:(UIView *)view {

    if (!view) {
        return;
    }

    if (self.hostView == view) {
        return;
    }

    self.hostView = view;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] AUTO home screen ready"
    );
}

- (void)handleAutomaticIconTap:(UIView *)icon {

    if (!icon || !icon.window) {
        return;
    }

    UIView *host = self.hostView;

    if (!host || !host.window) {
        return;
    }

    if (icon.window != host.window) {
        return;
    }

    if (![icon isDescendantOfView:host]) {
        return;
    }

    if (icon.hidden || icon.alpha < 0.1) {
        return;
    }

    if ([GNNativeMesh isRunning]) {
        return;
    }

    CGRect targetRect = [self targetRectForIcon:icon];

    if (CGRectIsEmpty(targetRect) ||
        CGRectIsNull(targetRect) ||
        CGRectIsInfinite(targetRect)) {
        return;
    }

    if (!isfinite(targetRect.origin.x) ||
        !isfinite(targetRect.origin.y) ||
        !isfinite(targetRect.size.width) ||
        !isfinite(targetRect.size.height)) {
        return;
    }

    if (CGRectGetWidth(targetRect) < 24.0 ||
        CGRectGetHeight(targetRect) < 24.0) {
        return;
    }

    if (!CGRectIntersectsRect(host.bounds, targetRect)) {
        return;
    }

    GNAnimationStyle style = GNAnimationStyleMacOS;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] AUTO icon detected | class=%{public}@ | rect=%{public}@",
        NSStringFromClass([icon class]),
        NSStringFromCGRect(targetRect)
    );
[[GNSourceIconProbe sharedInstance]
    captureIconView:icon];
    [[GNSystemAnimator sharedInstance]
        armWithTargetRect:targetRect
        fromView:host
        style:style];
}
@end