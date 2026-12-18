#import "GNMeshAnimator.h"

#import <SpriteKit/SpriteKit.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>
#import <os/log.h>
#import <math.h>

#pragma mark - Math

static inline CGFloat GNMeshClamp(CGFloat x) {

    return fmax(0.0, fmin(1.0, x));
}

static inline CGFloat GNMeshLerp(CGFloat a,
                                CGFloat b,
                                CGFloat t) {

    return a + (b - a) * t;
}

static inline CGFloat GNMeshSmooth(CGFloat x) {

    x = GNMeshClamp(x);

    return x * x * (3.0 - 2.0 * x);
}

static inline CGFloat GNMeshSmoother(CGFloat x) {

    x = GNMeshClamp(x);

    return x * x * x *
        (x * (x * 6.0 - 15.0) + 10.0);
}

#pragma mark - Private properties

@interface GNMeshAnimator ()

@property (nonatomic, strong)
    SKView *renderView;

@property (nonatomic, strong)
    SKScene *scene;

@property (nonatomic, strong)
    SKSpriteNode *sprite;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, assign)
    CGRect sourceRect;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    CGSize canvasSize;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    BOOL reversed;

@property (nonatomic, assign, readwrite)
    BOOL running;

@property (nonatomic, assign)
    vector_float2 *sourceVertices;

@property (nonatomic, assign)
    vector_float2 *destinationVertices;

@property (nonatomic, assign)
    NSInteger activeColumns;

@property (nonatomic, assign)
    NSInteger activeRows;

@property (nonatomic, copy)
    void (^completion)(void);

@end

@implementation GNMeshAnimator

#pragma mark - Initialization

- (instancetype)init {

    self = [super init];

    if (self) {

        _style = GNAnimationStyleMacOS;

        _columns = 8;

        _rows = 32;

        _duration = 1.1;

        _running = NO;
    }

    return self;
}

#pragma mark - Setup

- (void)animateImage:(UIImage *)image
              inView:(UIView *)hostView
            fromRect:(CGRect)sourceRect
              toRect:(CGRect)targetRect
             reverse:(BOOL)reverse
          completion:(void (^)(void))completion {

    [self cancel];

    if (!image.CGImage ||
        !hostView ||
        CGRectIsEmpty(hostView.bounds) ||
        CGRectIsEmpty(sourceRect) ||
        CGRectIsEmpty(targetRect)) {

        if (completion) {

            completion();
        }

        return;
    }

    self.sourceRect = sourceRect;

    self.targetRect = targetRect;

    self.canvasSize = hostView.bounds.size;

    self.reversed = reverse;

    self.completion = completion;

    self.activeColumns =
        MAX(2, MIN(self.columns, 24));

    self.activeRows =
        MAX(4, MIN(self.rows, 80));

    NSInteger vertexCount =
        (self.activeColumns + 1) *
        (self.activeRows + 1);

    self.sourceVertices =
        calloc(vertexCount, sizeof(vector_float2));

    self.destinationVertices =
        calloc(vertexCount, sizeof(vector_float2));

    if (!self.sourceVertices ||
        !self.destinationVertices) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Mesh allocation failed"
        );

        [self finish];

        return;
    }

    [self prepareSourceVertices];

    [self prepareRendererInView:hostView
                         image:image];

    self.running = YES;

    [self updateProgress:reverse ? 1.0 : 0.0];

    self.startTime = CACurrentMediaTime();

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 60;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] MESH START | %ldx%ld | vertices=%ld",
        (long)self.activeColumns,
        (long)self.activeRows,
        (long)vertexCount
    );
}

#pragma mark - Source geometry

- (void)prepareSourceVertices {

    NSInteger columns = self.activeColumns;

    NSInteger rows = self.activeRows;

    for (NSInteger row = 0; row <= rows; row++) {

        for (NSInteger column = 0;
             column <= columns;
             column++) {

            NSInteger index =
                row * (columns + 1) + column;

            float u =
                (float)column / (float)columns;

            float v =
                (float)row / (float)rows;

            self.sourceVertices[index] =
                (vector_float2){u, v};
        }
    }
}

#pragma mark - SpriteKit renderer

- (void)prepareRendererInView:(UIView *)hostView
                       image:(UIImage *)image {

    SKView *renderView =
        [[SKView alloc] initWithFrame:hostView.bounds];

    renderView.backgroundColor = UIColor.clearColor;

    renderView.opaque = NO;

    renderView.allowsTransparency = YES;

    renderView.userInteractionEnabled = NO;

    renderView.preferredFramesPerSecond = 60;

    renderView.ignoresSiblingOrder = YES;

    renderView.showsFPS = NO;

    renderView.showsNodeCount = NO;

    self.renderView = renderView;

    [hostView addSubview:renderView];

    SKScene *scene =
        [SKScene sceneWithSize:self.canvasSize];

    scene.backgroundColor = UIColor.clearColor;

    scene.scaleMode = SKSceneScaleModeResizeFill;

    scene.anchorPoint = CGPointZero;

    self.scene = scene;

    SKTexture *texture =
        [SKTexture textureWithImage:image];

    texture.filteringMode =
        SKTextureFilteringLinear;

    SKSpriteNode *sprite =
        [SKSpriteNode spriteNodeWithTexture:texture];

    sprite.anchorPoint = CGPointZero;

    sprite.position = CGPointZero;

    sprite.size = self.canvasSize;

    sprite.zPosition = 1.0;

    self.sprite = sprite;

    [scene addChild:sprite];

    [renderView presentScene:scene];
}

#pragma mark - Display link

- (void)tick:(CADisplayLink *)link {

    if (!self.running) {

        return;
    }

    if (!self.renderView.window) {

        [self finish];

        return;
    }

    CFTimeInterval elapsed =
        CACurrentMediaTime() - self.startTime;

    CGFloat t = GNMeshClamp(
        elapsed / MAX(self.duration, 0.01)
    );

    CGFloat progress =
        self.reversed ? 1.0 - t : t;

    [self updateProgress:progress];

    if (t >= 1.0) {

        [self finish];
    }
}

#pragma mark - Mesh geometry

- (CGPoint)pointForU:(CGFloat)u
                   v:(CGFloat)v
            progress:(CGFloat)p {

    CGRect source = self.sourceRect;

    CGRect target = self.targetRect;

    BOOL macStyle =
        self.style == GNAnimationStyleMacOS;

    BOOL targetBelow =
        CGRectGetMidY(target) >=
        CGRectGetMidY(source);

    // Ближайшие к иконке вершины
    // имеют большее значение influence.

    CGFloat influence =
        targetBelow ? v : 1.0 - v;

    CGFloat delay =
        macStyle ? 0.52 : 0.24;

    CGFloat verticalStrength =
        macStyle ? 0.72 : 0.32;

    CGFloat bendStrength =
        macStyle ? 0.13 : 0.045;

    CGFloat edgeStrength =
        macStyle ? 0.055 : 0.018;

    CGFloat localProgress =
        GNMeshClamp(
            (p - (1.0 - influence) * delay)
            / (1.0 - delay)
        );

    CGFloat horizontalProgress =
        macStyle
        ? GNMeshSmoother(localProgress)
        : GNMeshSmooth(localProgress);

    CGFloat verticalProgress =
        GNMeshSmooth(p);

    CGFloat wave = sin(M_PI * p);

    // Текущая ширина ряда сетки.

    CGFloat width = GNMeshLerp(
        CGRectGetWidth(source),
        CGRectGetWidth(target),
        horizontalProgress
    );

    // Центр текущего ряда.

    CGFloat centerX = GNMeshLerp(
        CGRectGetMidX(source),
        CGRectGetMidX(target),
        horizontalProgress
    );

    // Искривление в направлении иконки.

    CGFloat bend =
        wave *
        sin(M_PI * influence) *
        (CGRectGetMidX(target) -
         CGRectGetMidX(source)) *
        bendStrength;

    centerX += bend;

    // Горизонтальная координата вершины.

    CGFloat x =
        centerX + (u - 0.5) * width;

    // Высота всей деформируемой поверхности.

    CGFloat height = GNMeshLerp(
        CGRectGetHeight(source),
        CGRectGetHeight(target),
        verticalProgress
    );

    CGFloat top = GNMeshLerp(
        CGRectGetMinY(source),
        CGRectGetMinY(target),
        verticalProgress
    );

    // Вертикальное вытягивание сетки.

    CGFloat orientedV =
        targetBelow ? v : 1.0 - v;

    CGFloat warpedV =
        orientedV +
        verticalStrength *
        wave *
        orientedV *
        (1.0 - orientedV);

    CGFloat finalV =
        targetBelow ? warpedV : 1.0 - warpedV;

    CGFloat y = top + height * finalV;

    // Двумерная кривизна.
    // В отличие от Classic Renderer,
    // вертикальное положение теперь зависит и от X.

    CGFloat horizontalCurve =
        4.0 * u * (1.0 - u);

    CGFloat edgeCurve =
        horizontalCurve *
        sin(M_PI * v) *
        wave *
        height *
        edgeStrength;

    y += targetBelow ? edgeCurve : -edgeCurve;

    return CGPointMake(x, y);
}

#pragma mark - Update geometry

- (void)updateProgress:(CGFloat)progress {

    if (!self.sprite ||
        !self.sourceVertices ||
        !self.destinationVertices) {

        return;
    }

    CGFloat p = GNMeshClamp(progress);

    NSInteger columns = self.activeColumns;

    NSInteger rows = self.activeRows;

    CGFloat canvasWidth = self.canvasSize.width;

    CGFloat canvasHeight = self.canvasSize.height;

    if (canvasWidth <= 0.0 ||
        canvasHeight <= 0.0) {

        return;
    }

    for (NSInteger row = 0; row <= rows; row++) {

        for (NSInteger column = 0;
             column <= columns;
             column++) {

            NSInteger index =
                row * (columns + 1) + column;

            CGFloat u =
                (CGFloat)column / columns;

            // SpriteKit использует начало координат снизу,
            // UIKit использует начало координат сверху.

            CGFloat v =
                1.0 - (CGFloat)row / rows;

            CGPoint point =
                [self pointForU:u
                             v:v
                      progress:p];

            float normalizedX =
                (float)(point.x / canvasWidth);

            float normalizedY =
                (float)(1.0 - point.y / canvasHeight);

            self.destinationVertices[index] =
                (vector_float2){
                    normalizedX,
                    normalizedY
                };
        }
    }

    SKWarpGeometryGrid *grid =
        [SKWarpGeometryGrid
            gridWithColumns:columns
                       rows:rows
            sourcePositions:self.sourceVertices
              destPositions:self.destinationVertices];

    self.sprite.warpGeometry = grid;
}

#pragma mark - Cleanup

- (void)finish {

    void (^completion)(void) = self.completion;

    [self cancel];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] MESH FINISHED"
    );

    if (completion) {

        completion();
    }
}

- (void)cancel {

    self.running = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    self.sprite.warpGeometry = nil;

    [self.sprite removeFromParent];

    self.sprite = nil;

    [self.renderView presentScene:nil];

    self.renderView.paused = YES;

    [self.renderView removeFromSuperview];

    self.renderView = nil;

    self.scene = nil;

    if (self.sourceVertices) {

        free(self.sourceVertices);

        self.sourceVertices = NULL;
    }

    if (self.destinationVertices) {

        free(self.destinationVertices);

        self.destinationVertices = NULL;
    }

    self.completion = nil;
}

- (void)dealloc {

    [self.displayLink invalidate];

    if (_sourceVertices) {

        free(_sourceVertices);
    }

    if (_destinationVertices) {

        free(_destinationVertices);
    }
}

@end