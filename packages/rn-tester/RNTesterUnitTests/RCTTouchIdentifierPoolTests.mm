/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

#import <XCTest/XCTest.h>

#import <React/RCTIdentifierPool.h>
#import <React/RCTLog.h>
#import <React/RCTSurfacePointerHandler.h>
#import <React/RCTSurfaceTouchHandler.h>
#import <React/RCTTouchableComponentViewProtocol.h>
#import <hermes/hermes.h>
#import <react/renderer/components/view/TouchEventEmitter.h>
#import <react/renderer/core/EventBeat.h>
#import <react/renderer/core/EventDispatcher.h>
#import <react/renderer/core/EventQueueProcessor.h>
#import <react/renderer/runtimescheduler/RuntimeScheduler.h>

#import <functional>
#import <memory>

using namespace facebook::react;

// The number of identifiers in the pool of each handler.
static const NSUInteger kIdentifierCount = 17;

namespace {

// Records the identifier of the touch or the pointer in each event sent to a view.
class TouchIdentifierRecorder {
 public:
  TouchIdentifierRecorder() : runtimeScheduler_([](std::function<void(facebook::jsi::Runtime &)> && /*callback*/) {})
  {
    StatePipe statePipe = [](const StateUpdate & /*update*/) {};
    auto ownerBox = std::make_shared<EventBeat::OwnerBox>();
    dispatcher_ = std::make_shared<EventDispatcher>(
        EventQueueProcessor({}, {}, statePipe, {}),
        std::make_unique<EventBeat>(ownerBox, runtimeScheduler_),
        statePipe,
        std::weak_ptr<EventLogger>{});
    ownerBox->owner = dispatcher_;
    // Return true to keep the event out of the queue, which is never drained here
    dispatcher_->addListener(std::make_shared<const EventListener>([this](const RawEvent &event) {
      auto payload = event.eventPayload->asJSIValue(*runtime_).asObject(*runtime_);
      auto identifier = payload.getProperty(*runtime_, "identifier");
      if (identifier.isUndefined()) {
        identifier = payload.getProperty(*runtime_, "pointerId");
      }
      [identifiers addObject:@((NSInteger)identifier.asNumber())];
      return true;
    }));
    eventEmitter = std::make_shared<const TouchEventEmitter>(nullptr, dispatcher_);
  }

  NSMutableArray<NSNumber *> *identifiers = [NSMutableArray new];
  SharedTouchEventEmitter eventEmitter;

 private:
  std::unique_ptr<facebook::jsi::Runtime> runtime_ = facebook::hermes::makeHermesRuntime();
  RuntimeScheduler runtimeScheduler_;
  std::shared_ptr<EventDispatcher> dispatcher_;
};

} // namespace

@interface RCTTouchIdentifierRecordingView : UIView <RCTTouchableComponentViewProtocol>
@property (nonatomic, readonly) NSMutableArray<NSNumber *> *identifiers;
@end

@implementation RCTTouchIdentifierRecordingView {
  TouchIdentifierRecorder _recorder;
}

- (SharedTouchEventEmitter)touchEventEmitterAtPoint:(CGPoint)point
{
  return _recorder.eventEmitter;
}

- (NSMutableArray<NSNumber *> *)identifiers
{
  return _recorder.identifiers;
}

@end

@interface RCTTouchIdentifierTestTouch : UITouch
@property (nonatomic, strong) UIView *testView;
@property (nonatomic, assign) UITouchPhase testPhase;
@property (nonatomic, assign) UITouchType testType;
@end

@implementation RCTTouchIdentifierTestTouch

- (UIView *)view
{
  return _testView;
}

- (UITouchPhase)phase
{
  return _testPhase;
}

- (UITouchType)type
{
  return _testType;
}

- (CGPoint)locationInView:(UIView *)view
{
  return CGPointZero;
}

- (NSTimeInterval)timestamp
{
  return 1;
}

- (CGFloat)force
{
  return 0;
}

- (CGFloat)maximumPossibleForce
{
  return 1;
}

@end

@interface RCTTouchIdentifierTestEvent : UIEvent
@property (nonatomic, copy) NSSet<UITouch *> *testTouches;
@end

@implementation RCTTouchIdentifierTestEvent

- (NSSet<UITouch *> *)allTouches
{
  return _testTouches;
}

@end

// Both handlers implement this method.
@interface UIGestureRecognizer (RCTTouchIdentifierPoolTests)
- (int)_dequeueIdentifier;
@end

@interface RCTTouchIdentifierPoolTests : XCTestCase
@end

@implementation RCTTouchIdentifierPoolTests {
  UIView *_rootView;
  RCTTouchIdentifierRecordingView *_view;
  UIGestureRecognizer *_handler;
}

- (void)setUp
{
  [super setUp];

  // The handlers warn about the inconsistencies that these tests create
  RCTLogFunction previousLogFunction = RCTGetLogFunction();
  RCTSetLogFunction(
      ^(RCTLogLevel level, RCTLogSource source, NSString *fileName, NSNumber *lineNumber, NSString *message) {
        XCTAssertLessThanOrEqual(level, RCTLogLevelWarning, @"%@", message);
      });
  [self addTeardownBlock:^{
    RCTSetLogFunction(previousLogFunction);
  }];
}

- (void)forEachHandler:(void (^)(void))block
{
  for (Class handlerClass in @[ [RCTSurfaceTouchHandler class], [RCTSurfacePointerHandler class] ]) {
    [XCTContext runActivityNamed:NSStringFromClass(handlerClass)
                           block:^(id<XCTActivity> activity) {
                             CGRect frame = CGRectMake(0, 0, 100, 100);
                             self->_rootView = [[UIView alloc] initWithFrame:frame];
                             self->_view = [[RCTTouchIdentifierRecordingView alloc] initWithFrame:frame];
                             [self->_rootView addSubview:self->_view];
                             self->_handler = [handlerClass new];
                             [(RCTSurfaceTouchHandler *)self->_handler attachToView:self->_rootView];
                             block();
                           }];
  }
}

- (RCTTouchIdentifierTestTouch *)touchOfType:(UITouchType)type
{
  RCTTouchIdentifierTestTouch *touch = [RCTTouchIdentifierTestTouch new];
  touch.testView = _view;
  touch.testType = type;
  return touch;
}

// Delivers a touch in the given phase and returns the identifier that JavaScript receives, or nil without an event.
- (NSNumber *)deliverTouch:(RCTTouchIdentifierTestTouch *)touch phase:(UITouchPhase)phase
{
  touch.testPhase = phase;
  NSSet<UITouch *> *touches = [NSSet setWithObject:touch];
  RCTTouchIdentifierTestEvent *event = [RCTTouchIdentifierTestEvent new];
  event.testTouches = touches;

  [_view.identifiers removeAllObjects];
  switch (phase) {
    case UITouchPhaseBegan:
      [_handler touchesBegan:touches withEvent:event];
      break;
    case UITouchPhaseMoved:
      [_handler touchesMoved:touches withEvent:event];
      break;
    case UITouchPhaseCancelled:
      [_handler touchesCancelled:touches withEvent:event];
      break;
    default:
      [_handler touchesEnded:touches withEvent:event];
      break;
  }
  return _view.identifiers.firstObject;
}

// Begins touches and returns them by identifier, so a duplicate identifier makes the result smaller.
- (NSDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *)beginTouches:(NSUInteger)count
{
  NSMutableDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *touches = [NSMutableDictionary new];
  for (NSUInteger i = 0; i < count; i++) {
    RCTTouchIdentifierTestTouch *touch = [self touchOfType:UITouchTypeDirect];
    NSNumber *identifier = [self deliverTouch:touch phase:UITouchPhaseBegan];
    XCTAssertNotNil(identifier);
    if (identifier != nil) {
      touches[identifier] = touch;
    }
  }
  return touches;
}

- (void)leakIdentifiers:(NSUInteger)count
{
  for (NSUInteger i = 0; i < count; i++) {
    XCTAssertGreaterThanOrEqual([_handler _dequeueIdentifier], 0);
  }
}

- (void)testPoolReportsExhaustionAndReusesOnlyReleasedIdentifiers
{
  RCTIdentifierPool<3> pool;
  XCTAssertEqual(pool.dequeue(), 0);
  XCTAssertEqual(pool.dequeue(), 1);
  XCTAssertEqual(pool.dequeue(), 2);
  XCTAssertEqual(pool.dequeue(), -1);
  XCTAssertEqual(pool.dequeue(), -1);

  pool.enqueue(1);
  XCTAssertEqual(pool.dequeue(), 1);
  XCTAssertEqual(pool.dequeue(), -1);

  pool.reset();
  pool.markUsed(1);
  NSSet<NSNumber *> *identifiers = [NSSet setWithObjects:@(pool.dequeue()), @(pool.dequeue()), nil];
  XCTAssertEqualObjects(identifiers, ([NSSet setWithObjects:@0, @2, nil]));
  XCTAssertEqual(pool.dequeue(), -1);
}

- (void)testTouchThatBeginsTwiceKeepsItsIdentifier
{
  [self forEachHandler:^{
    for (NSUInteger i = 0; i < kIdentifierCount * 3; i++) {
      RCTTouchIdentifierTestTouch *touch = [self touchOfType:UITouchTypeDirect];
      NSNumber *identifier = [self deliverTouch:touch phase:UITouchPhaseBegan];
      XCTAssertNotNil(identifier);
      XCTAssertEqualObjects([self deliverTouch:touch phase:UITouchPhaseBegan], identifier);
      UITouchPhase lastPhase = i % 2 == 0 ? UITouchPhaseEnded : UITouchPhaseCancelled;
      XCTAssertEqualObjects([self deliverTouch:touch phase:lastPhase], identifier);
    }
    XCTAssertEqual([self beginTouches:kIdentifierCount].count, kIdentifierCount);
  }];
}

- (void)testLeakedIdentifiersAreReclaimedWithoutReusingActiveOnes
{
  [self forEachHandler:^{
    NSDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *activeTouches = [self beginTouches:3];
    [self leakIdentifiers:kIdentifierCount - 3];

    NSDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *newTouches = [self beginTouches:kIdentifierCount - 3];
    NSMutableSet<NSNumber *> *identifiers = [NSMutableSet setWithArray:activeTouches.allKeys];
    [identifiers addObjectsFromArray:newTouches.allKeys];
    XCTAssertEqual(identifiers.count, kIdentifierCount);

    [activeTouches
        enumerateKeysAndObjectsUsingBlock:^(NSNumber *identifier, RCTTouchIdentifierTestTouch *touch, BOOL *stop) {
          XCTAssertEqualObjects([self deliverTouch:touch phase:UITouchPhaseMoved], identifier);
        }];
  }];
}

- (void)testTouchBeyondTheLastIdentifierIsIgnored
{
  [self forEachHandler:^{
    NSDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *touches = [self beginTouches:kIdentifierCount];
    XCTAssertEqual(touches.count, kIdentifierCount);

    RCTTouchIdentifierTestTouch *ignoredTouch = [self touchOfType:UITouchTypeDirect];
    XCTAssertNil([self deliverTouch:ignoredTouch phase:UITouchPhaseBegan]);
    XCTAssertNil([self deliverTouch:ignoredTouch phase:UITouchPhaseMoved]);
    XCTAssertNil([self deliverTouch:ignoredTouch phase:UITouchPhaseEnded]);

    NSNumber *identifier = touches.allKeys.firstObject;
    XCTAssertEqualObjects([self deliverTouch:touches[identifier] phase:UITouchPhaseEnded], identifier);
    XCTAssertEqualObjects([self beginTouches:1].allKeys.firstObject, identifier);
  }];
}

- (void)testResetReleasesIdentifiersWithoutActiveTouches
{
  [self forEachHandler:^{
    NSNumber *firstIdentifier = [self beginTouches:1].allKeys.firstObject;
    [self->_handler reset];
    [self leakIdentifiers:1];
    [self->_handler reset];
    XCTAssertEqualObjects([self beginTouches:1].allKeys.firstObject, firstIdentifier);
  }];
}

- (void)testMouseAndPencilDoNotTakeIdentifiersFromThePool
{
  [self forEachHandler:^{
    if (![self->_handler isKindOfClass:[RCTSurfacePointerHandler class]]) {
      return;
    }
    RCTTouchIdentifierTestTouch *mouse = [self touchOfType:UITouchTypeIndirectPointer];
    RCTTouchIdentifierTestTouch *pencil = [self touchOfType:UITouchTypePencil];
    XCTAssertEqualObjects([self deliverTouch:mouse phase:UITouchPhaseBegan], @0);
    XCTAssertEqualObjects([self deliverTouch:pencil phase:UITouchPhaseBegan], @1);

    // Reclaiming must not treat the reserved identifiers as pool identifiers
    [self leakIdentifiers:kIdentifierCount];
    NSDictionary<NSNumber *, RCTTouchIdentifierTestTouch *> *touches = [self beginTouches:kIdentifierCount];
    XCTAssertEqual(touches.count, kIdentifierCount);
    XCTAssertNil(touches[@0]);
    XCTAssertNil(touches[@1]);
    XCTAssertNil([self deliverTouch:[self touchOfType:UITouchTypeDirect] phase:UITouchPhaseBegan]);
  }];
}

@end
