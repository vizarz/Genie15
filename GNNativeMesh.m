#import "GNNativeMesh.h"
#import "GNGenieAnimator.h"

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <math.h>
#import <string.h>

#pragma mark - Experimental mesh types

typedef struct {

    CGFloat x;
    CGFloat y;
    CGFloat z;

} GNMeshPoint3D;

typedef struct {

    CGPoint from;

    GNMeshPoint3D to;

} GNMeshVertex;

#pragma mark - Configuration

#define GN_NATIVE_ROWS 24
#define GN_NATIVE_COLUMNS 6

#define GN_NATIVE_DURATION 2.8

#pragma mark - Helpers

static BOOL GNIsIntegerType(const char *type) {

    if (!type || !type[0]) {

        return NO;
    }

    return type[1] == '\0' &&
        strchr("qQ", type[0]) != NULL;
}

static BOOL GNIsVertexType(const char *type) {

    if (!type || type[0] != '{') {

        return NO;
    }

    NSUInteger size = 0;
    NSUInteger alignment = 0;

    NSGetSizeAndAlignment(
        type,
        &size,
        &alignment
    );

    if (size != sizeof(GNMeshVertex) ||
        alignment != __alignof__(GNMeshVertex)) {

        return NO;
    }

    // Ожидаем структуру с двумя компонентами:
    // CGPoint и трёхмерная точка из CGFloat.

    const char *fields = strchr(type, '=');

    if (!fields) {

        return NO;
    }

    fields++;

    if (*fields != '{') {

        return NO;
    }

    const char *first = strchr(fields, '=');

    if (!first ||
        strncmp(first + 1, "dd}", 3) != 0) {

        return NO;
    }

    const char *secondStruct = first + 4;

    if (*secondStruct != '{') {

        return NO;
    }

    const char *second = strchr(secondStruct, '=');

    if (!second ||
        strcmp(second + 1, "ddd}}") != 0) {

        return NO;
    }

    return YES;
}

#pragma mark - Private interface

@interface GNNativeMesh ()

@property (nonatomic, strong)
    CALayer *demoLayer;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, strong)
    id baseMesh;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    NSUInteger vertexCount;

@property (nonatomic, assign)
    GNMeshVertex *originalVertices;

@property (nonatomic, assign)
    BOOL running;

@property (nonatomic, assign)
    NSUInteger frameCount;

@end

@implementation GNNativeMesh

#pragma mark - Native Mesh API information

+ (NSString *)signatureForClass:(Class)cls
                           name:(NSString *)name
                    classMethod:(BOOL)classMethod {

    if (!cls) {

        return @"CLASS MISSING";
    }

    SEL selector = NSSelectorFromString(name);

    Method method =
        classMethod
        ? class_getClassMethod(cls, selector)
        : class_getInstanceMethod(cls, selector);

    if (!method) {

        return @"MISSING";
    }

    const char *encoding =
        method_getTypeEncoding(method);

    if (!encoding) {

        return @"NO ENCODING";
    }

    return [NSString stringWithUTF8String:encoding];
}

+ (void)printDiagnostics {

    Class mesh =
        NSClassFromString(@"CAMeshTransform");

    Class mutableMesh =
        NSClassFromString(@"CAMutableMeshTransform");

    Class layer = [CALayer class];

    NSMutableString *report =
        [NSMutableString string];

    [report appendString:
        @"Native Mesh API | "];

    [report appendFormat:
        @"CAMeshTransform=%@ | ",
        mesh ? @"YES" : @"NO"];

    [report appendFormat:
        @"CAMutableMeshTransform=%@ | ",
        mutableMesh ? @"YES" : @"NO"];

    NSString *factorySelector =
        @"meshTransformWithVertexCount:vertices:faceCount:faces:";

    NSString *initSelector =
        @"initWithVertexCount:vertices:faceCount:faces:";

    [report appendFormat:
        @"FACTORY=%@ | ",
        [self signatureForClass:mesh
                          name:factorySelector
                   classMethod:YES]];

    [report appendFormat:
        @"MUTABLE_FACTORY=%@ | ",
        [self signatureForClass:mutableMesh
                          name:factorySelector
                   classMethod:YES]];

    [report appendFormat:
        @"INIT=%@ | ",
        [self signatureForClass:mesh
                          name:initSelector
                   classMethod:NO]];

    [report appendFormat:
        @"COUNT=%@ | ",
        [self signatureForClass:mesh
                          name:@"vertexCount"
                   classMethod:NO]];

    [report appendFormat:
        @"VERTEX=%@ | ",
        [self signatureForClass:mesh
                          name:@"vertexAtIndex:"
                   classMethod:NO]];

    [report appendFormat:
        @"FACE=%@ | ",
        [self signatureForClass:mesh
                          name:@"faceAtIndex:"
                   classMethod:NO]];

    [report appendFormat:
        @"REPLACE=%@ | ",
        [self signatureForClass:mutableMesh
                          name:@"replaceVertexAtIndex:withVertex:"
                   classMethod:NO]];

    [report appendFormat:
        @"ADD_VERTEX=%@ | ",
        [self signatureForClass:mutableMesh
                          name:@"addVertex:"
                   classMethod:NO]];

    [report appendFormat:
        @"ADD_FACE=%@ | ",
        [self signatureForClass:mutableMesh
                          name:@"addFace:"
                   classMethod:NO]];

    [report appendFormat:
        @"LAYER_SET=%@ | ",
        [self signatureForClass:layer
                          name:@"setMeshTransform:"
                   classMethod:NO]];

    [report appendFormat:
        @"LAYER_GET=%@",
        [self signatureForClass:layer
                          name:@"meshTransform"
                   classMethod:NO]];

    os_log_with_type(
        OS_LOG_DEFAULT,
        OS_LOG_TYPE_DEFAULT,
        "[Genie15] NATIVE REPORT: %{public}@",
        report
    );

    // Дополнительный вывод самых важных сигнатур.
    // На случай обрезки длинной строки в Console.app.

    dispatch_after(

        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(0.7 * NSEC_PER_SEC)
        ),

        dispatch_get_main_queue(),

        ^{

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] FACTORY: %{public}@",
                [self signatureForClass:mesh
                                  name:factorySelector
                           classMethod:YES]
            );
        }
    );

    dispatch_after(

        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(1.4 * NSEC_PER_SEC)
        ),

        dispatch_get_main_queue(),

        ^{

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] VERTEX: %{public}@ | FACE: %{public}@",
                [self signatureForClass:mesh
                                  name:@"vertexAtIndex:"
                           classMethod:NO],

                [self signatureForClass:mesh
                                  name:@"faceAtIndex:"
                           classMethod:NO]
            );
        }
    );

    dispatch_after(

        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(2.1 * NSEC_PER_SEC)
        ),

        dispatch_get_main_queue(),

        ^{

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] LAYER SET: %{public}@ | GET: %{public}@",
                [self signatureForClass:layer
                                  name:@"setMeshTransform:"
                           classMethod:NO],

                [self signatureForClass:layer
                                  name:@"meshTransform"
                           classMethod:NO]
            );
        }
    );
}
#pragma mark - Availability

+ (BOOL)isSupported {

    Class cls =
        NSClassFromString(@"CAMutableMeshTransform");

    if (!cls) {

        return NO;
    }

    SEL factory =
        NSSelectorFromString(
            @"identityMeshTransformWithNumberOfRows:numberOfColumns:"
        );

    SEL setter =
        NSSelectorFromString(@"setMeshTransform:");

    if (![cls respondsToSelector:factory] ||
        ![CALayer instancesRespondToSelector:setter]) {

        return NO;
    }

    NSMethodSignature *factorySignature =
        [cls methodSignatureForSelector:factory];

    NSMethodSignature *setterSignature =
        [CALayer instanceMethodSignatureForSelector:setter];

    if (!factorySignature ||
        factorySignature.numberOfArguments != 4 ||
        factorySignature.methodReturnType[0] != '@' ||
        !GNIsIntegerType(
            [factorySignature getArgumentTypeAtIndex:2]
        ) ||
        !GNIsIntegerType(
            [factorySignature getArgumentTypeAtIndex:3]
        )) {

        return NO;
    }

    if (!setterSignature ||
        setterSignature.numberOfArguments != 3 ||
        setterSignature.methodReturnType[0] != 'v' ||
        [setterSignature getArgumentTypeAtIndex:2][0] != '@') {

        return NO;
    }

    return YES;
}

#pragma mark - Create identity mesh

- (id)createIdentityMesh {

    Class cls =
        NSClassFromString(@"CAMutableMeshTransform");

    SEL selector =
        NSSelectorFromString(
            @"identityMeshTransformWithNumberOfRows:numberOfColumns:"
        );

    NSMethodSignature *signature =
        [cls methodSignatureForSelector:selector];

    if (!signature) {

        return nil;
    }

    NSInvocation *invocation =
        [NSInvocation
            invocationWithMethodSignature:signature];

    invocation.target = cls;
    invocation.selector = selector;

    NSUInteger rows = GN_NATIVE_ROWS;

    NSUInteger columns = GN_NATIVE_COLUMNS;

    [invocation setArgument:&rows atIndex:2];

    [invocation setArgument:&columns atIndex:3];

    [invocation invoke];

    __unsafe_unretained id result = nil;

    [invocation getReturnValue:&result];

    return result;
}

#pragma mark - Validate mesh interface

- (BOOL)validateMesh:(id)mesh {

    if (!mesh) {

        return NO;
    }

    SEL countSelector =
        NSSelectorFromString(@"vertexCount");

    SEL readSelector =
        NSSelectorFromString(@"vertexAtIndex:");

    SEL writeSelector =
        NSSelectorFromString(
            @"replaceVertexAtIndex:withVertex:"
        );

    NSMethodSignature *countSignature =
        [mesh methodSignatureForSelector:countSelector];

    NSMethodSignature *readSignature =
        [mesh methodSignatureForSelector:readSelector];

    NSMethodSignature *writeSignature =
        [mesh methodSignatureForSelector:writeSelector];

    if (!countSignature ||
        !readSignature ||
        !writeSignature) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE incomplete mesh interface"
        );

        return NO;
    }

    if (countSignature.numberOfArguments != 2 ||
        !GNIsIntegerType(countSignature.methodReturnType)) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE unexpected count signature"
        );

        return NO;
    }

    if (readSignature.numberOfArguments != 3 ||
        !GNIsIntegerType(
            [readSignature getArgumentTypeAtIndex:2]
        ) ||
        !GNIsVertexType(readSignature.methodReturnType)) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE unexpected vertex read signature"
        );

        return NO;
    }

    if (writeSignature.numberOfArguments != 4 ||
        writeSignature.methodReturnType[0] != 'v' ||
        !GNIsIntegerType(
            [writeSignature getArgumentTypeAtIndex:2]
        ) ||
        !GNIsVertexType(
            [writeSignature getArgumentTypeAtIndex:3]
        )) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE unexpected vertex write signature"
        );

        return NO;
    }

    return YES;
}

#pragma mark - Read original geometry

- (BOOL)prepareVertices {

    SEL countSelector =
        NSSelectorFromString(@"vertexCount");

    NSMethodSignature *countSignature =
        [self.baseMesh
            methodSignatureForSelector:countSelector];

    NSInvocation *countInvocation =
        [NSInvocation
            invocationWithMethodSignature:countSignature];

    countInvocation.target = self.baseMesh;

    countInvocation.selector = countSelector;

    [countInvocation invoke];

    NSUInteger count = 0;

    [countInvocation getReturnValue:&count];

    if (count < 4 || count > 4096) {

        return NO;
    }

    self.vertexCount = count;

    self.originalVertices =
        calloc(count, sizeof(GNMeshVertex));

    if (!self.originalVertices) {

        return NO;
    }

    SEL readSelector =
        NSSelectorFromString(@"vertexAtIndex:");

    NSMethodSignature *signature =
        [self.baseMesh
            methodSignatureForSelector:readSelector];

    NSInvocation *invocation =
        [NSInvocation
            invocationWithMethodSignature:signature];

    invocation.target = self.baseMesh;

    invocation.selector = readSelector;

    for (NSUInteger i = 0; i < count; i++) {

        GNMeshVertex vertex = {0};

        [invocation setArgument:&i atIndex:2];

        [invocation invoke];

        [invocation getReturnValue:&vertex];

        if (!isfinite(vertex.to.x) ||
            !isfinite(vertex.to.y) ||
            !isfinite(vertex.to.z) ||
            vertex.to.x < -0.01 ||
            vertex.to.x > 1.01 ||
            vertex.to.y < -0.01 ||
            vertex.to.y > 1.01) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] NATIVE unexpected vertex coordinates"
            );

            return NO;
        }

        self.originalVertices[i] = vertex;
    }

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] NATIVE vertices prepared: %lu",
        (unsigned long)count
    );

    return YES;
}

#pragma mark - Assign mesh

- (void)applyMesh:(id)mesh {

    if (!self.demoLayer) {

        return;
    }

    SEL selector =
        NSSelectorFromString(@"setMeshTransform:");

    NSMethodSignature *signature =
        [self.demoLayer
            methodSignatureForSelector:selector];

    if (!signature) {

        return;
    }

    NSInvocation *invocation =
        [NSInvocation
            invocationWithMethodSignature:signature];

    invocation.target = self.demoLayer;

    invocation.selector = selector;

    __unsafe_unretained id argument = mesh;

    [invocation setArgument:&argument atIndex:2];

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    [invocation invoke];

    [CATransaction commit];
}

#pragma mark - Deformation

- (void)updateStrength:(CGFloat)strength {

    if (!self.baseMesh ||
        !self.originalVertices ||
        !self.demoLayer) {

        return;
    }

    id mesh = [self.baseMesh mutableCopy];

    if (!mesh || mesh == self.baseMesh ||
        ![self validateMesh:mesh]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE mutable copy unsupported"
        );

        [self finish];

        return;
    }

    SEL selector =
        NSSelectorFromString(
            @"replaceVertexAtIndex:withVertex:"
        );

    NSMethodSignature *signature =
        [mesh methodSignatureForSelector:selector];

    NSInvocation *invocation =
        [NSInvocation
            invocationWithMethodSignature:signature];

    invocation.target = mesh;

    invocation.selector = selector;

    for (NSUInteger i = 0;
         i < self.vertexCount;
         i++) {

        GNMeshVertex vertex =
            self.originalVertices[i];

        CGFloat x = vertex.to.x;

        CGFloat y = vertex.to.y;

        // Усиливаем сужение к нижнему краю.

        CGFloat influence = y * y;

        CGFloat squeeze =
            1.0 - 0.80 * strength * influence;

        // Сужение вокруг центра поверхности.

        CGFloat newX =
            0.5 + (x - 0.5) * squeeze;

        // Небольшой изгиб вправо.

        newX +=
            0.12 *
            strength *
            influence;

        // Вертикальное вытягивание.

        CGFloat newY =
            y +
            0.38 *
            strength *
            y *
            (1.0 - y);

        vertex.to.x = newX;

        vertex.to.y = newY;

        [invocation setArgument:&i atIndex:2];

        [invocation setArgument:&vertex atIndex:3];

        [invocation invoke];
    }

    [self applyMesh:mesh];
}

#pragma mark - Demo

+ (void)runDemoInView:(UIView *)view {

    if (!view.window ||
        CGRectIsEmpty(view.bounds)) {

        return;
    }

    [self printDiagnostics];

    if (![self isSupported]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE identity API unsupported"
        );

        return;
    }

    GNNativeMesh *animator =
        [[GNNativeMesh alloc] init];

    @try {

        [animator startInView:view];

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE exception: %{public}@",
            exception.reason
        );

        [animator finish];
    }
}

- (void)startInView:(UIView *)view {

    self.baseMesh = [self createIdentityMesh];

    if (![self validateMesh:self.baseMesh]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE mesh validation failed"
        );

        return;
    }

    if (![self prepareVertices]) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE vertex preparation failed"
        );

        [self finish];

        return;
    }

    CGFloat width = CGRectGetWidth(view.bounds);

    CGFloat height = CGRectGetHeight(view.bounds);

    CGRect rect = CGRectMake(
        28.0,
        70.0,
        width - 56.0,
        height - 140.0
    );

    UIImage *image =
        [GNGenieAnimator
            demoImageWithSize:rect.size
                        style:GNAnimationStyleMacOS];

    CALayer *layer = [CALayer layer];

    layer.frame = rect;

    layer.contents =
        (__bridge id)image.CGImage;

    layer.contentsScale = image.scale;

    layer.contentsGravity = kCAGravityResize;

    layer.masksToBounds = NO;

    self.demoLayer = layer;

    [view.layer addSublayer:layer];

    [self applyMesh:self.baseMesh];

    self.running = YES;

    self.frameCount = 0;

    self.startTime = CACurrentMediaTime();

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 60;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] NATIVE CALayer demo started"
    );
}

#pragma mark - Display link

- (void)tick:(CADisplayLink *)link {

    if (!self.running) {

        return;
    }

    @autoreleasepool {

        @try {

            CFTimeInterval elapsed =
                CACurrentMediaTime() - self.startTime;

            CGFloat progress =
                fmin(1.0, elapsed / GN_NATIVE_DURATION);

            CGFloat strength =
                sin(M_PI * progress);

            strength = strength * strength;

            [self updateStrength:strength];

            self.frameCount++;

            if (progress >= 1.0) {

                [self finish];
            }

        } @catch (NSException *exception) {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] NATIVE animation error: %{public}@",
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

    self.baseMesh = nil;

    if (self.originalVertices) {

        free(self.originalVertices);

        self.originalVertices = NULL;
    }

    if (wasRunning) {

        CFTimeInterval elapsed =
            CACurrentMediaTime() - self.startTime;

        CGFloat fps =
            self.frameCount / MAX(elapsed, 0.001);

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] NATIVE FINISHED | "
            "frames=%lu | duration=%.3f | callbacks/s=%.1f",
            (unsigned long)self.frameCount,
            elapsed,
            fps
        );
    }
}

- (void)dealloc {

    if (_originalVertices) {

        free(_originalVertices);
    }
}

@end