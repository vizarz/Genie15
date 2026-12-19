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

// Размер тестовой сетки.

#define GN_NATIVE_COLUMNS 6
#define GN_NATIVE_ROWS 24

// Продолжительность отдельных этапов.

#define GN_INITIAL_HOLD 0.4
#define GN_DEFORM_DURATION 1.25
#define GN_DEFORM_HOLD 0.4
#define GN_RETURN_DURATION 1.25
#define GN_FINAL_HOLD 0.3

// Интенсивность деформации.

#define GN_SQUEEZE 0.82
#define GN_BEND 0.22
#define GN_STRETCH 0.55

#pragma mark - Mesh structures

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

- (GNNativeVertex)vertexForU:(CGFloat)u
                          v:(CGFloat)v
                   strength:(CGFloat)strength {

    GNNativeVertex vertex = {0};

    // Исходное положение на поверхности.

    vertex.from = CGPointMake(u, v);

    CGFloat s = GNNativeClamp(strength);

    // Влияние на вершины усиливается
    // ближе к нижнему краю.

    CGFloat influence =
        v * v * (3.0 - 2.0 * v);

    // Нелинейное сужение поверхности.

    CGFloat squeeze =
        1.0 - GN_SQUEEZE * s * influence;

    // Смещение центра вправо.

    CGFloat centerX =
        0.5 + GN_BEND * s * influence;

    CGFloat x =
        centerX + (u - 0.5) * squeeze;

    // Вертикальное вытягивание.

    CGFloat y =
        v +
        GN_STRETCH *
        s *
        v *
        (1.0 - v);

    vertex.to.x = x;

    vertex.to.y = y;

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

#pragma mark - Demo entry point

+ (void)runDemoInView:(UIView *)view {

    if (!view ||
        !view.window ||
        CGRectIsEmpty(view.bounds)) {

        return;
    }

    if (GNActiveDemo) {

        return;
    }

    if (![self isSupported]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE API validation FAILED"
        );

        return;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] NATIVE API validation PASSED"
    );

    GNNativeMesh *animator =
        [[GNNativeMesh alloc] init];

    GNActiveDemo = animator;

    @try {

        [animator startInView:view];

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE setup exception: "
            "%{public}@ | %{public}@",
            exception.name,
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

    CGFloat width =
        CGRectGetWidth(view.bounds);

    CGFloat height =
        CGRectGetHeight(view.bounds);

    if (width < 100.0 ||
        height < 200.0) {

        [self finish];

        return;
    }

    CGRect rect = CGRectMake(
        24.0,
        60.0,
        width - 48.0,
        height - 120.0
    );

    UIImage *image =
        [GNGenieAnimator
            demoImageWithSize:rect.size
                        style:GNAnimationStyleMacOS];

    if (!image.CGImage) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE image creation failed"
        );

        [self finish];

        return;
    }

    CALayer *layer = [CALayer layer];

    layer.frame = rect;

    layer.contents =
        (__bridge id)image.CGImage;

    layer.contentsScale = image.scale;

    layer.contentsGravity = kCAGravityResize;

    layer.backgroundColor =
        UIColor.clearColor.CGColor;

    layer.masksToBounds = NO;

    self.demoLayer = layer;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] NATIVE creating identity mesh"
    );

    if (![self applyStrength:0.0]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE identity mesh FAILED"
        );

        [self finish];

        return;
    }

    id assignedMesh =
        [layer meshTransform];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] NATIVE mesh assigned: %{public}@",
        assignedMesh ? @"YES" : @"NO"
    );

    if (!assignedMesh) {

        [self finish];

        return;
    }

    [view.layer addSublayer:layer];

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
        "[Genie15] NATIVE START | "
        "grid=%dx%d | vertices=%d | faces=%d",
        GN_NATIVE_COLUMNS,
        GN_NATIVE_ROWS,
        (GN_NATIVE_COLUMNS + 1) *
        (GN_NATIVE_ROWS + 1),
        GN_NATIVE_COLUMNS * GN_NATIVE_ROWS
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

            CGFloat strength = 0.0;

            CGFloat deformStart =
                GN_INITIAL_HOLD;

            CGFloat deformEnd =
                deformStart + GN_DEFORM_DURATION;

            CGFloat returnStart =
                deformEnd + GN_DEFORM_HOLD;

            CGFloat returnEnd =
                returnStart + GN_RETURN_DURATION;

            CGFloat finishTime =
                returnEnd + GN_FINAL_HOLD;

            if (elapsed < deformStart) {

                strength = 0.0;

            } else if (elapsed < deformEnd) {

                CGFloat t =
                    (elapsed - deformStart)
                    / GN_DEFORM_DURATION;

                strength = GNNativeSmooth(t);

            } else if (elapsed < returnStart) {

                strength = 1.0;

            } else if (elapsed < returnEnd) {

                CGFloat t =
                    (elapsed - returnStart)
                    / GN_RETURN_DURATION;

                strength =
                    1.0 - GNNativeSmooth(t);

            } else {

                strength = 0.0;
            }

            self.frameCount++;

            // Не пересоздаём сетку,
            // когда поверхность не меняется.

            if (fabs(strength - self.lastStrength)
                > 0.0001) {

                if (![self applyStrength:strength]) {

                    os_log(
                        OS_LOG_DEFAULT,
                        "[Genie15] NATIVE update failed"
                    );

                    [self finish];

                    return;
                }
            }

            if (elapsed >= finishTime) {

                [self finish];
            }

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] NATIVE tick exception: "
                "%{public}@ | %{public}@",
                exception.name,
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

@end