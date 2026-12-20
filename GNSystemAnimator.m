#import "GNSystemAnimator.h"
#import "GNNativeMesh.h"
#import "GNClosingProbe.h"
#import "GNSourceIconProbe.h"
#import "GNTimingProbe.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#pragma mark - Configuration

// Сколько времени после выбора иконки
// даётся на открытие приложения.
#define GN_OPEN_REVERSAL_THRESHOLD 0.012
#define GN_OPEN_PROGRESS_TIMEOUT 0.120
#define GN_ARM_TIMEOUT 1.5

// Жёсткое ограничение продолжительности
// применения тестовой деформации.

#define GN_ACTIVE_TIMEOUT 1.5

// Максимальное время отсутствия движения.

#define GN_STALL_TIMEOUT 0.25

#pragma mark - Math

static inline CGFloat GNSystemClamp(CGFloat value) {

    return fmax(0.0, fmin(1.0, value));
}

#pragma mark - Private interface

@interface GNSystemAnimator ()

@property (nonatomic, strong)
    NSHashTable<UIView *> *containers;

@property (nonatomic, strong)
    NSMapTable<UIView *, NSValue *> *previousRects;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, weak)
    UIView *activeContainer;

@property (nonatomic, weak)
    CALayer *activeLayer;

@property (nonatomic, strong)
    id originalMesh;

@property (nonatomic, strong)
    id installedMesh;

@property (nonatomic, assign)
    CGRect targetScreenRect;

@property (nonatomic, assign)
    GNAnimationStyle style;

@property (nonatomic, assign)
    BOOL armed;

@property (nonatomic, assign)
    BOOL active;

@property (nonatomic, assign)
    CFTimeInterval armTime;

@property (nonatomic, assign)
    CFTimeInterval activeTime;

@property (nonatomic, assign)
    CFTimeInterval lastMovementTime;

@property (nonatomic, assign)
    CGFloat lastProgress;

@property (nonatomic, assign)
    NSUInteger meshUpdates;
@property (nonatomic, assign)
    CGFloat peakOpeningProgress;

@property (nonatomic, assign)
    CGFloat lastMeaningfulProgress;

@property (nonatomic, assign)
    CFTimeInterval lastOpeningAdvanceTime;
@end

@implementation GNSystemAnimator

#pragma mark - Singleton

+ (instancetype)sharedInstance {

    static GNSystemAnimator *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        instance =
            [[GNSystemAnimator alloc] init];

    });

    return instance;
}

- (instancetype)init {

    self = [super init];

    if (self) {

        _containers =
            [NSHashTable weakObjectsHashTable];

        _previousRects =
            [NSMapTable weakToStrongObjectsMapTable];
    }

    return self;
}

#pragma mark - Container registration

- (void)registerContainer:(UIView *)container {

    if (!container) {

        return;
    }

    [self.containers addObject:container];
}

- (void)unregisterContainer:(UIView *)container {

    if (!container) {

        return;
    }

    if (container == self.activeContainer) {

        [self finishWithReason:@"CONTAINER DETACHED"];
    }

    [self.containers removeObject:container];

    [self.previousRects removeObjectForKey:container];
}

#pragma mark - Arm experiment

- (void)armWithTargetRect:(CGRect)targetRect
                 fromView:(UIView *)view
                    style:(GNAnimationStyle)style {
    [[GNClosingProbe sharedInstance] stop];
    if (!view.window ||
        CGRectIsEmpty(targetRect)) {

        return;
    }

    [self cancel];

    if (![GNNativeMesh isSupported]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM native API unavailable"
        );

        return;
    }

    // Координаты переводим в систему экрана,
    // поскольку домашний экран и контейнер
    // могут находиться в разных UIWindow.

    self.targetScreenRect =
        [view convertRect:targetRect
        toCoordinateSpace:view.window.screen.coordinateSpace];

    self.style = style;

    self.armed = YES;

    self.active = NO;

    self.armTime = CACurrentMediaTime();

    self.meshUpdates = 0;

    self.lastProgress = -1.0;

    self.peakOpeningProgress = -1.0;

    self.lastMeaningfulProgress = -1.0;

    self.lastOpeningAdvanceTime =
        CACurrentMediaTime();

    [self.previousRects removeAllObjects];

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 60;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] SYSTEM ARMED | "
        "target=%{public}@ | style=%{public}@ | "
        "containers=%lu",
        NSStringFromCGRect(self.targetScreenRect),
        style == GNAnimationStyleMacOS
            ? @"macOS"
            : @"iOS",
        (unsigned long)self.containers.count
    );
}

#pragma mark - Presentation geometry

- (BOOL)getPresentationRect:(CGRect *)result
                    forView:(UIView *)view {

    UIWindow *window = view.window;

    if (!view ||
        !window ||
        view.hidden ||
        window.hidden) {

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

    CGRect windowRect =
        [presentation
            convertRect:presentation.bounds
                toLayer:windowPresentation];

    if (CGRectIsEmpty(windowRect) ||
        CGRectIsInfinite(windowRect) ||
        !isfinite(windowRect.origin.x) ||
        !isfinite(windowRect.origin.y) ||
        !isfinite(windowRect.size.width) ||
        !isfinite(windowRect.size.height)) {

        return NO;
    }

    CGRect screenRect =
        [window convertRect:windowRect
          toCoordinateSpace:window.screen.coordinateSpace];

    *result = screenRect;

    return YES;
}

#pragma mark - Progress

- (CGFloat)progressForRect:(CGRect)rect
              screenBounds:(CGRect)screenBounds {

    CGFloat iconWidth =
        CGRectGetWidth(self.targetScreenRect);

    CGFloat screenWidth =
        CGRectGetWidth(screenBounds);

    CGFloat availableWidth =
        screenWidth - iconWidth;

    if (availableWidth <= 1.0) {

        return 1.0;
    }

    return GNSystemClamp(
        (CGRectGetWidth(rect) - iconWidth)
        / availableWidth
    );
}

#pragma mark - Candidate selection

- (void)findOpeningContainer {

    NSArray<UIView *> *views =
        self.containers.allObjects;

    UIView *bestView = nil;

    CGRect bestRect = CGRectZero;

    CGFloat bestScore = CGFLOAT_MAX;

    for (UIView *view in views) {

        CGRect rect = CGRectZero;

        if (![self getPresentationRect:&rect
                               forView:view]) {

            [self.previousRects
                removeObjectForKey:view];

            continue;
        }

        CGRect screenBounds =
            view.window.screen.bounds;

        NSValue *previousValue =
            [self.previousRects objectForKey:view];

        [self.previousRects
            setObject:[NSValue valueWithCGRect:rect]
               forKey:view];

        if (!previousValue) {

            continue;
        }

        CGRect previousRect =
            previousValue.CGRectValue;

        CGFloat width =
            CGRectGetWidth(rect);

        CGFloat previousWidth =
            CGRectGetWidth(previousRect);

        CGFloat deltaWidth =
            width - previousWidth;

        // Только раскрытие, не закрытие.

        if (deltaWidth < 0.5) {

            continue;
        }

        CGFloat progress =
            [self progressForRect:rect
                     screenBounds:screenBounds];

        // Ищем раннюю часть перехода.

        if (progress < 0.025 ||
            progress > 0.68) {

            continue;
        }

        CGPoint currentCenter =
            CGPointMake(
                CGRectGetMidX(rect),
                CGRectGetMidY(rect)
            );

        // Не используем соседние карточки,
        // центр которых находится за экраном.

        if (!CGRectContainsPoint(
            screenBounds,
            currentCenter
        )) {

            continue;
        }

        // Начальная область расширяющегося
        // представления должна быть в окрестности
        // выбранной пользователем иконки.

        CGRect expandedRect =
            CGRectInset(previousRect, -55.0, -55.0);

        if (!CGRectIntersectsRect(
            expandedRect,
            self.targetScreenRect
        )) {

            continue;
        }

        CGFloat dx =
            CGRectGetMidX(previousRect) -
            CGRectGetMidX(self.targetScreenRect);

        CGFloat dy =
            CGRectGetMidY(previousRect) -
            CGRectGetMidY(self.targetScreenRect);

        CGFloat score = hypot(dx, dy);

        if (score < bestScore) {

            bestScore = score;

            bestView = view;

            bestRect = rect;
        }
    }

    if (bestView) {

        [self beginTransitionForView:bestView
                                rect:bestRect];
    }
}

#pragma mark - Begin transition

- (void)beginTransitionForView:(UIView *)view
                         rect:(CGRect)rect {

    if (self.active ||
        !self.armed ||
        !view.window) {

        return;
    }

    CALayer *layer = view.layer;

    id existingMesh =
        [GNNativeMesh meshForLayer:layer];

    // Не перезаписываем существующую
    // системную или стороннюю сетку.

    if (existingMesh) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM existing mesh detected, skipping"
        );

        [self finishWithReason:@"EXISTING MESH"];

        return;
    }

    self.activeContainer = view;
    [[GNTimingProbe sharedInstance]
    beginWithContainer:view
    closing:NO];

    self.activeLayer = layer;

    self.originalMesh = existingMesh;

    self.active = YES;

    self.activeTime = CACurrentMediaTime();

    self.lastMovementTime = self.activeTime;

    self.lastProgress = -1.0;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] SYSTEM OPENING DETECTED | "
        "class=%{public}@ | rect=%{public}@",
        NSStringFromClass(view.class),
        NSStringFromCGRect(rect)
    );

    [self updateActiveTransition];
}

#pragma mark - Update native deformation

- (void)updateActiveTransition {

    UIView *view = self.activeContainer;

    CALayer *layer = self.activeLayer;

    if (!view ||
        !layer ||
        !view.window ||
        layer != view.layer) {

        [self finishWithReason:@"VIEW LOST"];

        return;
    }

    CFTimeInterval now =
        CACurrentMediaTime();

    if (now - self.activeTime >
        GN_ACTIVE_TIMEOUT) {

        [self finishWithReason:@"ACTIVE TIMEOUT"];

        return;
    }

    CGRect rect = CGRectZero;

    if (![self getPresentationRect:&rect
                           forView:view]) {

        [self finishWithReason:@"PRESENTATION LOST"];

        return;
    }

    CGRect screenBounds =
        view.window.screen.bounds;

    if (!CGRectIntersectsRect(rect, screenBounds)) {

        [self finishWithReason:@"OFFSCREEN"];

        return;
    }

    CGFloat progress =
        [self progressForRect:rect
                 screenBounds:screenBounds];
[[GNTimingProbe sharedInstance]
    inspectContainer:self.activeContainer
    progress:progress];
    // Приложение практически полностью открыто.

    if (progress >= 0.995) {

        [self finishWithReason:@"OPENED"];

        return;
    }

    // Отмена или изменение направления.

        CFTimeInterval advanceNow =
        CACurrentMediaTime();

    if (self.peakOpeningProgress < 0.0) {

        self.peakOpeningProgress = progress;

        self.lastMeaningfulProgress = progress;

        self.lastOpeningAdvanceTime = advanceNow;
    }

    if (progress > self.peakOpeningProgress) {

        self.peakOpeningProgress = progress;
    }

    CGFloat reversalAmount =
        self.peakOpeningProgress - progress;

    if (reversalAmount >
        GN_OPEN_REVERSAL_THRESHOLD) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] OPEN INTERRUPTED | peak=%.1f%% | current=%.1f%% | reversal=%.1f%%",
            (double)(self.peakOpeningProgress * 100.0),
            (double)(progress * 100.0),
            (double)(reversalAmount * 100.0)
        );

        [self finishWithReason:@"INTERRUPTED"];

        return;
    }

    if (progress >
        self.lastMeaningfulProgress + 0.002) {

        self.lastMeaningfulProgress = progress;

        self.lastOpeningAdvanceTime = advanceNow;
    }

    CFTimeInterval noAdvanceDuration =
        advanceNow - self.lastOpeningAdvanceTime;

    if (progress < 0.97 &&
        noAdvanceDuration >
        GN_OPEN_PROGRESS_TIMEOUT) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] OPEN INTERRUPTED | progress=%.1f%% | noAdvance=%.3fs",
            (double)(progress * 100.0),
            noAdvanceDuration
        );

        [self finishWithReason:
            @"INTERRUPTED NO ADVANCE"];

        return;
    }

    if (self.lastProgress >= 0.0 &&
        fabs(progress - self.lastProgress) < 0.0005) {

        if (now - self.lastMovementTime >
            GN_STALL_TIMEOUT) {

            [self finishWithReason:@"STALLED"];
        }

        return;
    }

    // Если другой компонент изменил сетку,
    // прекращаем вмешательство.

    if (self.installedMesh) {

        id currentMesh =
            [GNNativeMesh meshForLayer:layer];

        if (currentMesh != self.installedMesh) {

            [self finishWithReason:@"MESH REPLACED"];

            return;
        }
    }

    self.lastMovementTime = now;

    id mesh =
        [GNNativeMesh
            systemMeshWithProgress:progress
                        targetRect:self.targetScreenRect
                      screenBounds:screenBounds
                             style:self.style];

    if (!mesh) {

        [self finishWithReason:@"MESH CREATION FAILED"];

        return;
    }

    [GNNativeMesh setMesh:mesh
                 forLayer:layer];

    // Сохраняем фактическое значение свойства:
    // CALayer может скопировать переданный объект.

    self.installedMesh =
        [GNNativeMesh meshForLayer:layer];

    if (!self.installedMesh) {

        [self finishWithReason:@"MESH ASSIGNMENT FAILED"];

        return;
    }

    self.lastProgress = progress;

    self.meshUpdates++;

    if (self.meshUpdates == 1 ||
        self.meshUpdates % 6 == 0) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM MESH | "
            "progress=%.1f%% | updates=%lu",
            progress * 100.0,
            (unsigned long)self.meshUpdates
        );
    }
}

#pragma mark - Display link

- (void)tick:(CADisplayLink *)link {

    if (!self.armed) {

        return;
    }

    @autoreleasepool {

        @try {

            if (self.active) {

                [self updateActiveTransition];

                return;
            }

            CFTimeInterval elapsed =
                CACurrentMediaTime() - self.armTime;

            if (elapsed > GN_ARM_TIMEOUT) {

                [self finishWithReason:@"ARM TIMEOUT"];

                return;
            }

            [self findOpeningContainer];

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SYSTEM exception: %{public}@",
                exception.reason
            );

            [self finishWithReason:@"EXCEPTION"];
        }
    }
}

#pragma mark - Cleanup

- (void)finishWithReason:(NSString *)reason {
    [[GNTimingProbe sharedInstance]
    finishWithReason:reason];
    if ([reason isEqualToString:@"OPENED"] &&
        self.activeContainer) {
        [[GNSourceIconProbe sharedInstance]
    openingFinished];

        [[GNClosingProbe sharedInstance]
            startAfterOpeningContainer:self.activeContainer
            targetRect:self.targetScreenRect];
    }
    BOOL wasArmed = self.armed;

    self.armed = NO;

    self.active = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    CALayer *layer = self.activeLayer;

    @try {

        if (layer && self.installedMesh) {

            id currentMesh =
                [GNNativeMesh meshForLayer:layer];

            // Не затрагиваем сетку,
            // установленную другим компонентом.

            if (currentMesh == self.installedMesh) {

                [GNNativeMesh
                    setMesh:self.originalMesh
                   forLayer:layer];
            }
        }

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM restore exception: %{public}@",
            exception.reason
        );
    }

    self.activeContainer = nil;

    self.activeLayer = nil;

    self.installedMesh = nil;

    self.originalMesh = nil;

    [self.previousRects removeAllObjects];

    if (wasArmed) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SYSTEM FINISHED | "
            "reason=%{public}@ | updates=%lu",
            reason,
            (unsigned long)self.meshUpdates
        );
    }
}

- (void)cancel {

    [self finishWithReason:@"CANCELLED"];
}

@end