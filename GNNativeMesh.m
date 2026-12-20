#import "GNNativeMesh.h"
#import "GNGenieAnimator.h"

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <objc/runtime.h>
#import <os/log.h>

#import <math.h>
#import <string.h>
#import <stdint.h>

#pragma mark - Configuration

// Плотность нативной сетки.
#pragma mark - Enhanced closing configuration

#define GN_ENHANCED_CLOSING 1

#define GN_CLOSE_SQUEEZE_MAC 0.76
#define GN_CLOSE_STRETCH_MAC 0.62

#define GN_CLOSE_SQUEEZE_IOS 0.42
#define GN_CLOSE_STRETCH_IOS 0.30

#define GN_CLOSE_INTENSITY_POWER 0.72
#define GN_NATIVE_COLUMNS 8
#define GN_NATIVE_ROWS 32

// Тестовые продолжительности анимаций.

#define GN_MAC_OPEN_DURATION 1.05
#define GN_MAC_CLOSE_DURATION 1.05

#define GN_IOS_OPEN_DURATION 0.72
#define GN_IOS_CLOSE_DURATION 0.72

// Пауза в полностью открытом состоянии.

#define GN_OPEN_HOLD 0.65
// Соответствует:
// CAPoint3D=ddd

typedef struct {

    CGFloat x;
    CGFloat y;
    CGFloat z;

} GNPoint3D;

// Соответствует:
// CAMeshVertex={CGPoint=dd}{CAPoint3D=ddd}

typedef struct {

    CGPoint from;

    GNPoint3D to;

} GNNativeVertex;

// Соответствует:
// CAMeshFace=[4I][4f]

typedef struct {

    uint32_t indices[4];

    float weights[4];

} GNNativeFace;

// Проверка размеров на этапе компиляции.

_Static_assert(
    sizeof(GNNativeVertex) == 40,
    "Invalid mesh vertex size"
);

_Static_assert(
    sizeof(GNNativeFace) == 32,
    "Invalid mesh face size"
);

#pragma mark - Private API declarations

@protocol GNMutableMeshAPI <NSObject>

- (void)addVertex:(GNNativeVertex)vertex;

- (void)addFace:(GNNativeFace)face;

- (NSUInteger)vertexCount;

- (NSUInteger)faceCount;

- (void)replaceVertexAtIndex:(NSUInteger)index
                  withVertex:(GNNativeVertex)vertex;

@end

@interface CALayer (GNNativeMeshAPI)

- (void)setMeshTransform:(id)mesh;

- (id)meshTransform;

@end

#pragma mark - Math

static inline CGFloat GNNativeClamp(CGFloat x) {

    return fmax(0.0, fmin(1.0, x));
}

static inline CGFloat GNNativeSmooth(CGFloat x) {

    x = GNNativeClamp(x);

    return x * x * (3.0 - 2.0 * x);
}
static inline CGFloat GNNativeLerp(
    CGFloat a,
    CGFloat b,
    CGFloat t
) {

    return a + (b - a) * t;
}

static inline CGFloat GNNativeSmoother(CGFloat x) {

    x = GNNativeClamp(x);

    return x * x * x *
        (x * (x * 6.0 - 15.0) + 10.0);
}

#pragma mark - Runtime validation

static BOOL GNCheckStructureMethod(
    Class cls,
    SEL selector,
    const char *expectedType,
    NSUInteger expectedSize
) {

    if (!cls) {

        return NO;
    }

    NSMethodSignature *signature =
        [cls instanceMethodSignatureForSelector:selector];

    if (!signature ||
        signature.numberOfArguments != 3 ||
        signature.methodReturnType[0] != 'v') {

        return NO;
    }

    const char *argument =
        [signature getArgumentTypeAtIndex:2];

    if (!argument ||
        strcmp(argument, expectedType) != 0) {

        return NO;
    }

    NSUInteger size = 0;

    NSGetSizeAndAlignment(
        argument,
        &size,
        NULL
    );

    return size == expectedSize;
}

#pragma mark - Private properties

@interface GNNativeMesh ()

@property (nonatomic, strong)
    CALayer *demoLayer;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, weak)
    UIView *hostView;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    NSUInteger frameCount;

@property (nonatomic, assign)
    NSUInteger renderedCount;

@property (nonatomic, assign)
    CGFloat lastStrength;

@property (nonatomic, assign)
    BOOL running;
    
@property (nonatomic, assign)
    CGRect sourceRect;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    CGSize canvasSize;

@property (nonatomic, assign)
    GNAnimationStyle style;

@property (nonatomic, assign)
    NSTimeInterval openingDuration;

@property (nonatomic, assign)
    NSTimeInterval closingDuration;

@end

@implementation GNNativeMesh

static GNNativeMesh *GNActiveDemo = nil;

#pragma mark - Availability

+ (BOOL)isSupported {

    Class meshClass =
        NSClassFromString(
            @"CAMutableMeshTransform"
        );

    if (!meshClass) {

        return NO;
    }

    BOOL vertexSupported =
        GNCheckStructureMethod(
            meshClass,
            @selector(addVertex:),
            "{CAMeshVertex={CGPoint=dd}{CAPoint3D=ddd}}",
            sizeof(GNNativeVertex)
        );

    BOOL faceSupported =
        GNCheckStructureMethod(
            meshClass,
            @selector(addFace:),
            "{CAMeshFace=[4I][4f]}",
            sizeof(GNNativeFace)
        );

    NSMethodSignature *countSignature =
        [meshClass
            instanceMethodSignatureForSelector:
                @selector(vertexCount)];

    BOOL countSupported =
        countSignature &&
        countSignature.numberOfArguments == 2 &&
        strcmp(
            countSignature.methodReturnType,
            @encode(NSUInteger)
        ) == 0;

    NSMethodSignature *setter =
        [CALayer
            instanceMethodSignatureForSelector:
                @selector(setMeshTransform:)];

    BOOL setterSupported =
        setter &&
        setter.numberOfArguments == 3 &&
        setter.methodReturnType[0] == 'v' &&
        [setter getArgumentTypeAtIndex:2][0] == '@';

    NSMethodSignature *getter =
        [CALayer
            instanceMethodSignatureForSelector:
                @selector(meshTransform)];

    BOOL getterSupported =
        getter &&
        getter.numberOfArguments == 2 &&
        getter.methodReturnType[0] == '@';

    return vertexSupported &&
           faceSupported &&
           countSupported &&
           setterSupported &&
           getterSupported;
}

+ (BOOL)isRunning {

    return GNActiveDemo != nil;
}

#pragma mark - Geometry

#pragma mark - Native Genie Geometry

- (GNNativeVertex)vertexForU:(CGFloat)u
                          v:(CGFloat)v
                   strength:(CGFloat)strength {

    GNNativeVertex vertex = {0};

    // Исходная текстура всегда занимает
    // нормализованное пространство 0...1.

    vertex.from = CGPointMake(u, v);

    // 0 = полностью открыто.
    // 1 = полностью свёрнуто.

    CGFloat p = GNNativeClamp(strength);

    CGRect source = self.sourceRect;

    CGRect target = self.targetRect;

    CGFloat canvasWidth =
        self.canvasSize.width;

    CGFloat canvasHeight =
        self.canvasSize.height;

    if (canvasWidth <= 0.0 ||
        canvasHeight <= 0.0) {

        vertex.to.x = u;

        vertex.to.y = v;

        vertex.to.z = 0.0;

        return vertex;
    }

    BOOL macStyle =
        self.style == GNAnimationStyleMacOS;

    BOOL targetBelow =
        CGRectGetMidY(target) >=
        CGRectGetMidY(source);

    // Параметры двух стилей.

    CGFloat delay =
        macStyle ? 0.52 : 0.24;

    CGFloat verticalStrength =
        macStyle ? 0.68 : 0.30;

    CGFloat bendStrength =
        macStyle ? 0.10 : 0.035;

    CGFloat edgeStrength =
        macStyle ? 0.035 : 0.012;

    // Вершины, расположенные ближе к иконке,
    // начинают деформироваться раньше.

    CGFloat influence =
        targetBelow ? v : 1.0 - v;

    CGFloat localProgress =
        GNNativeClamp(
            (p - (1.0 - influence) * delay)
            / (1.0 - delay)
        );

    CGFloat horizontalProgress =
        macStyle
        ? GNNativeSmoother(localProgress)
        : GNNativeSmooth(localProgress);

    CGFloat verticalProgress =
        GNNativeSmooth(p);

    CGFloat wave =
        sin(M_PI * p);

    // Текущая ширина ряда сетки.

    CGFloat width =
        GNNativeLerp(
            CGRectGetWidth(source),
            CGRectGetWidth(target),
            horizontalProgress
        );

    // Центр текущего ряда.

    CGFloat centerX =
        GNNativeLerp(
            CGRectGetMidX(source),
            CGRectGetMidX(target),
            horizontalProgress
        );

    // Дополнительное искривление.

    CGFloat horizontalDistance =
        CGRectGetMidX(target) -
        CGRectGetMidX(source);

    CGFloat bend =
        wave *
        sin(M_PI * influence) *
        horizontalDistance *
        bendStrength;

    centerX += bend;

    // Ограничиваем смещение центра
    // границами полотна.

    centerX = fmax(
        width * 0.5,
        fmin(
            canvasWidth - width * 0.5,
            centerX
        )
    );

    CGFloat x =
        centerX + (u - 0.5) * width;

    // Изменение высоты поверхности.

    CGFloat height =
        GNNativeLerp(
            CGRectGetHeight(source),
            CGRectGetHeight(target),
            verticalProgress
        );

    CGFloat top =
        GNNativeLerp(
            CGRectGetMinY(source),
            CGRectGetMinY(target),
            verticalProgress
        );

    // Вертикальное вытягивание.

    CGFloat orientedV =
        targetBelow ? v : 1.0 - v;

    CGFloat warpedV =
        orientedV +
        verticalStrength *
        wave *
        orientedV *
        (1.0 - orientedV);

    CGFloat finalV =
        targetBelow
        ? warpedV
        : 1.0 - warpedV;

    CGFloat y =
        top + height * finalV;

    // Дополнительная кривизна
    // горизонтальных линий сетки.

    CGFloat horizontalCurve =
        4.0 * u * (1.0 - u);

    CGFloat edgeCurve =
        horizontalCurve *
        sin(M_PI * v) *
        wave *
        height *
        edgeStrength;

    y += targetBelow
        ? edgeCurve
        : -edgeCurve;

    // Возвращаем координаты в нормализованную
    // систему Core Animation.

    vertex.to.x = x / canvasWidth;

    vertex.to.y = y / canvasHeight;

    vertex.to.z = 0.0;

    return vertex;
}

#pragma mark - Native mesh creation

- (id)createMeshWithStrength:(CGFloat)strength {

    Class meshClass =
        NSClassFromString(
            @"CAMutableMeshTransform"
        );

    if (!meshClass) {

        return nil;
    }

    id<GNMutableMeshAPI> mesh =
        [[meshClass alloc] init];

    if (!mesh) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE mesh init returned nil"
        );

        return nil;
    }

    // Убеждаемся, что init вернул
    // объект с ожидаемыми методами.

    if (![mesh respondsToSelector:@selector(addVertex:)] ||
        ![mesh respondsToSelector:@selector(addFace:)] ||
        ![mesh respondsToSelector:@selector(vertexCount)]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE invalid mesh object"
        );

        return nil;
    }

    // Для этой реализации необходима пустая сетка.

    if ([mesh vertexCount] != 0) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE mesh is not empty"
        );

        return nil;
    }

    const NSUInteger columns =
        GN_NATIVE_COLUMNS;

    const NSUInteger rows =
        GN_NATIVE_ROWS;

    const NSUInteger stride =
        columns + 1;

    // Создание вершин.

    for (NSUInteger row = 0;
         row <= rows;
         row++) {

        CGFloat v = (CGFloat)row / rows;

        for (NSUInteger column = 0;
             column <= columns;
             column++) {

            CGFloat u = (CGFloat)column / columns;

            GNNativeVertex vertex =
                [self vertexForU:u
                              v:v
                       strength:strength];

            [mesh addVertex:vertex];
        }
    }

    NSUInteger expectedVertices =
        (columns + 1) * (rows + 1);

    NSUInteger actualVertices =
        [mesh vertexCount];

    if (actualVertices != expectedVertices) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE wrong vertex count: %lu/%lu",
            (unsigned long)actualVertices,
            (unsigned long)expectedVertices
        );

        return nil;
    }

    // Создание четырёхугольных граней.

    for (NSUInteger row = 0;
         row < rows;
         row++) {

        for (NSUInteger column = 0;
             column < columns;
             column++) {

            uint32_t topLeft =
                (uint32_t)(row * stride + column);

            uint32_t topRight =
                topLeft + 1;

            uint32_t bottomLeft =
                topLeft + (uint32_t)stride;

            uint32_t bottomRight =
                bottomLeft + 1;

            GNNativeFace face = {0};

            face.indices[0] = topLeft;
            face.indices[1] = topRight;
            face.indices[2] = bottomRight;
            face.indices[3] = bottomLeft;

            face.weights[0] = 0.0f;
            face.weights[1] = 0.0f;
            face.weights[2] = 0.0f;
            face.weights[3] = 0.0f;

            [mesh addFace:face];
        }
    }

    return mesh;
}

#pragma mark - Apply mesh

- (BOOL)applyStrength:(CGFloat)strength {

    if (!self.demoLayer) {

        return NO;
    }

    id mesh =
        [self createMeshWithStrength:strength];

    if (!mesh) {

        return NO;
    }

    [CATransaction begin];

    @try {

        [CATransaction setDisableActions:YES];

        [self.demoLayer setMeshTransform:mesh];

    } @finally {

        [CATransaction commit];
    }

    self.renderedCount++;

    self.lastStrength = strength;

    return YES;
}
#pragma mark - Progress control

- (void)updateProgress:(CGFloat)progress {

    CGFloat p =
        GNNativeClamp(progress);

    if (!self.demoLayer) {

        return;
    }

    if (fabs(p - self.lastStrength) < 0.0001) {

        return;
    }

    if (![self applyStrength:p]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native progress update failed"
        );

        [self finish];

        return;
    }

    // Плавное появление из иконки
    // и исчезновение в конце сворачивания.

    CGFloat visibility =
        GNNativeSmooth(
            (1.0 - p) / 0.10
        );

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    self.demoLayer.opacity = (float)visibility;

    [CATransaction commit];
}
#pragma mark - Demo entry point

+ (void)runDemoInView:(UIView *)view
           targetRect:(CGRect)targetRect
                style:(GNAnimationStyle)style {

    if (!view ||
        !view.window ||
        CGRectIsEmpty(view.bounds) ||
        CGRectIsEmpty(targetRect)) {

        return;
    }

    if (GNActiveDemo) {

        return;
    }

    if (![self isSupported]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native Mesh API unsupported"
        );

        return;
    }

    GNNativeMesh *animator =
        [[GNNativeMesh alloc] init];

    animator.style = style;

    animator.canvasSize = view.bounds.size;

    animator.targetRect = CGRectOffset(
        targetRect,
        -CGRectGetMinX(view.bounds),
        -CGRectGetMinY(view.bounds)
    );

    CGFloat width =
        CGRectGetWidth(view.bounds);

    CGFloat height =
        CGRectGetHeight(view.bounds);

    animator.sourceRect = CGRectMake(
        12.0,
        38.0,
        width - 24.0,
        height - 76.0
    );

    BOOL macStyle =
        style == GNAnimationStyleMacOS;

    animator.openingDuration =
        macStyle
        ? GN_MAC_OPEN_DURATION
        : GN_IOS_OPEN_DURATION;

    animator.closingDuration =
        macStyle
        ? GN_MAC_CLOSE_DURATION
        : GN_IOS_CLOSE_DURATION;

    GNActiveDemo = animator;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] FULL NATIVE | "
        "style=%{public}@ target=%{public}@",
        macStyle ? @"macOS" : @"iOS",
        NSStringFromCGRect(targetRect)
    );

    @try {

        [animator startInView:view];

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native setup exception: %{public}@",
            exception.reason
        );

        [animator finish];
    }
}

+ (void)stopDemo {

    [GNActiveDemo finish];
}

#pragma mark - Demo setup

- (void)startInView:(UIView *)view {

    self.hostView = view;

    self.frameCount = 0;

    self.renderedCount = 0;

    self.lastStrength = -1.0;

    UIImage *image =
        [GNGenieAnimator
            demoImageWithSize:self.sourceRect.size
                        style:self.style];

    if (!image.CGImage) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native image creation failed"
        );

        [self finish];

        return;
    }

    CALayer *layer = [CALayer layer];

    // Теперь сам слой занимает всю область
    // домашнего экрана.
    //
    // За фактическое положение текстуры
    // полностью отвечает Mesh Transform.

    layer.frame = view.bounds;

    layer.contents =
        (__bridge id)image.CGImage;

    layer.contentsScale = image.scale;

    layer.contentsGravity = kCAGravityResize;

    layer.backgroundColor =
        UIColor.clearColor.CGColor;

    layer.masksToBounds = NO;

    // Убираем резкое появление карточки.

    layer.opacity = 0.0f;

    self.demoLayer = layer;

    // Начинаем строго с геометрии иконки.

    if (![self applyStrength:1.0]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native initial mesh failed"
        );

        [self finish];

        return;
    }

    if (![layer meshTransform]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native mesh assignment failed"
        );

        [self finish];

        return;
    }

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    [view.layer addSublayer:layer];

    [CATransaction commit];

    self.running = YES;

    self.startTime = CACurrentMediaTime();

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 60;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] FULL NATIVE START | "
        "grid=%dx%d | vertices=%d",
        GN_NATIVE_COLUMNS,
        GN_NATIVE_ROWS,
        (GN_NATIVE_COLUMNS + 1) *
        (GN_NATIVE_ROWS + 1)
    );
}
#pragma mark - Display Link

- (void)tick:(CADisplayLink *)link {

    if (!self.running) {

        return;
    }

    if (!self.hostView.window ||
        !self.demoLayer.superlayer) {

        [self finish];

        return;
    }

    @autoreleasepool {

        @try {

            CFTimeInterval elapsed =
                CACurrentMediaTime() - self.startTime;

            CGFloat openEnd =
                self.openingDuration;

            CGFloat closeStart =
                openEnd + GN_OPEN_HOLD;

            CGFloat closeEnd =
                closeStart + self.closingDuration;

            CGFloat progress = 0.0;

            // Открытие из иконки.

            if (elapsed < openEnd) {

                CGFloat t =
                    elapsed / self.openingDuration;

                progress = 1.0 - GNNativeClamp(t);

            }

            // Полностью открытое состояние.

            else if (elapsed < closeStart) {

                progress = 0.0;

            }

            // Закрытие обратно в иконку.

            else if (elapsed < closeEnd) {

                CGFloat t =
                    (elapsed - closeStart)
                    / self.closingDuration;

                progress = GNNativeClamp(t);

            }

            // Завершение.

            else {

                [self updateProgress:1.0];

                [self finish];

                return;
            }

            self.frameCount++;

            [self updateProgress:progress];

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Native animation exception: "
                "%{public}@",
                exception.reason
            );

            [self finish];
        }
    }
}
#pragma mark - Cleanup

- (void)finish {

    BOOL wasRunning = self.running;

    self.running = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    [self.demoLayer removeFromSuperlayer];

    self.demoLayer = nil;

    self.hostView = nil;

    if (wasRunning) {

        CFTimeInterval elapsed =
            CACurrentMediaTime() - self.startTime;

        CGFloat callbacksPerSecond =
            self.frameCount / MAX(elapsed, 0.001);

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE FINISHED | "
            "duration=%.3fs | callbacks=%lu | "
            "meshUpdates=%lu | callbacks/s=%.1f",
            elapsed,
            (unsigned long)self.frameCount,
            (unsigned long)self.renderedCount,
            callbacksPerSecond
        );
    }

    if (GNActiveDemo == self) {

        GNActiveDemo = nil;
    }
}
#pragma mark - System layer access

+ (id)meshForLayer:(CALayer *)layer {

    if (!layer ||
        ![layer respondsToSelector:
            @selector(meshTransform)]) {

        return nil;
    }

    return [layer meshTransform];
}

+ (void)setMesh:(id)mesh
       forLayer:(CALayer *)layer {

    if (!layer ||
        ![layer respondsToSelector:
            @selector(setMeshTransform:)]) {

        return;
    }

    [CATransaction begin];

    @try {

        [CATransaction setDisableActions:YES];

        [layer setMeshTransform:mesh];

    } @finally {

        [CATransaction commit];
    }
}

#pragma mark - System transition geometry

+ (id)systemMeshWithProgress:(CGFloat)progress
                  targetRect:(CGRect)targetRect
                screenBounds:(CGRect)screenBounds
                       style:(GNAnimationStyle)style {

    return [self
        systemMeshWithProgress:progress
        targetRect:targetRect
        screenBounds:screenBounds
        style:style
        closing:NO];
}

+ (id)systemMeshWithProgress:(CGFloat)progress
                  targetRect:(CGRect)targetRect
                screenBounds:(CGRect)screenBounds
                       style:(GNAnimationStyle)style
                     closing:(BOOL)closing {

    CGFloat p = GNNativeClamp(progress);

    if (CGRectIsEmpty(screenBounds) ||
        CGRectIsEmpty(targetRect)) {

        return nil;
    }

    Class meshClass =
        NSClassFromString(
            @"CAMutableMeshTransform"
        );

    if (!meshClass) {

        return nil;
    }

    id<GNMutableMeshAPI> mesh =
        [[meshClass alloc] init];

    if (!mesh ||
        [mesh vertexCount] != 0) {

        return nil;
    }

    const NSUInteger columns = 6;

    const NSUInteger rows = 24;

    const NSUInteger stride = columns + 1;

    BOOL macStyle =
        style == GNAnimationStyleMacOS;

    BOOL enhancedClosing =
        closing && GN_ENHANCED_CLOSING;

    // В первом системном тесте используем
    // умеренную интенсивность деформации.

    CGFloat squeezeStrength =
        macStyle ? 0.58 : 0.34;

    CGFloat stretchStrength =
        macStyle ? 0.38 : 0.20;

    if (enhancedClosing) {

        squeezeStrength =
            macStyle
                ? GN_CLOSE_SQUEEZE_MAC
                : GN_CLOSE_SQUEEZE_IOS;

        stretchStrength =
            macStyle
                ? GN_CLOSE_STRETCH_MAC
                : GN_CLOSE_STRETCH_IOS;
    }

    CGFloat intensity =
        sin(M_PI * p);

    intensity =
        GNNativeClamp(intensity);

    if (enhancedClosing) {

        intensity = pow(
            GNNativeClamp(intensity),
            GN_CLOSE_INTENSITY_POWER
        );

        intensity =
            GNNativeClamp(intensity);
    }
    BOOL targetBelow =
        CGRectGetMidY(targetRect) >=
        CGRectGetMidY(screenBounds);

    CGFloat screenWidth =
        CGRectGetWidth(screenBounds);

    CGFloat targetNormalizedX =
        (CGRectGetMidX(targetRect) -
         CGRectGetMinX(screenBounds))
        / screenWidth;

    targetNormalizedX =
        GNNativeClamp(targetNormalizedX);

    // Направление влево или вправо.

    CGFloat directionX =
        targetNormalizedX * 2.0 - 1.0;

    for (NSUInteger row = 0;
         row <= rows;
         row++) {

        CGFloat v =
            (CGFloat)row / rows;

        CGFloat orientedV =
            targetBelow ? v : 1.0 - v;

        CGFloat influence =
        GNNativeSmooth(orientedV);

        if (enhancedClosing) {

            CGFloat neckProgress =
                (orientedV - 0.08) / 0.78;

            neckProgress =
                GNNativeClamp(neckProgress);

            influence =
                GNNativeSmooth(neckProgress);
        }

        CGFloat localIntensity =
            intensity * influence;

        // Дополнительное сужение.
        // Масштабированием уже занимается iOS.

        CGFloat width =
            1.0 -
            squeezeStrength *
            localIntensity;

        // Смещение узкой части
        // в сторону выбранной иконки.

        CGFloat centerX =
            0.5 +
            directionX *
            (1.0 - width) *
            0.5;

        CGFloat verticalWarp =
            stretchStrength *
            intensity *
            orientedV *
            (1.0 - orientedV);

        CGFloat warpedV =
            orientedV + verticalWarp;

        CGFloat y =
            targetBelow
            ? warpedV
            : 1.0 - warpedV;

        for (NSUInteger column = 0;
             column <= columns;
             column++) {

            CGFloat u =
                (CGFloat)column / columns;

            CGFloat x =
                centerX + (u - 0.5) * width;

            GNNativeVertex vertex = {0};

            vertex.from =
                CGPointMake(u, v);

            vertex.to.x = x;

            vertex.to.y = y;

            vertex.to.z = 0.0;

            [mesh addVertex:vertex];
        }
    }

    NSUInteger expectedVertexCount =
        (columns + 1) * (rows + 1);

    if ([mesh vertexCount] !=
        expectedVertexCount) {

        return nil;
    }

    for (NSUInteger row = 0;
         row < rows;
         row++) {

        for (NSUInteger column = 0;
             column < columns;
             column++) {

            uint32_t topLeft =
                (uint32_t)(row * stride + column);

            uint32_t topRight =
                topLeft + 1;

            uint32_t bottomLeft =
                topLeft + (uint32_t)stride;

            uint32_t bottomRight =
                bottomLeft + 1;

            GNNativeFace face = {0};

            face.indices[0] = topLeft;

            face.indices[1] = topRight;

            face.indices[2] = bottomRight;

            face.indices[3] = bottomLeft;

            [mesh addFace:face];
        }
    }

    return mesh;
}
@end