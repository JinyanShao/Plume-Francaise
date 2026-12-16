#pragma once
#import <Foundation/Foundation.h>

extern NSInteger gCLTTestFailureCount;

void CLTRecordFailure(const char *file, int line, NSString *message);

@interface XCTestExpectation : NSObject
@property(nonatomic, copy) NSString *expectationDescription;
@property(atomic, assign) BOOL fulfilled;
- (instancetype)initWithDescription:(NSString *)desc;
- (void)fulfill;
@end

@interface XCTestCase : NSObject
- (void)setUp;
- (void)tearDown;
- (XCTestExpectation *)expectationWithDescription:(NSString *)description;
- (void)waitForExpectations:(NSArray<XCTestExpectation *> *)expectations timeout:(NSTimeInterval)seconds;
@end

static inline NSString *CLTFormatExtra(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static inline NSString *CLTFormatExtra(NSString *fmt, ...) {
    if (!fmt)
        return @"";
    va_list args;
    va_start(args, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    return [NSString stringWithFormat:@" (%@)", s];
}

#define CLT_EXTRA_MSG(...) CLTFormatExtra(nil, ##__VA_ARGS__)

static inline NSString *CLTOptionalMsg(int dummy, ...) {
    return @"";
}

#define XCTAssertTrue(expr, ...)                                                                                   \
    do {                                                                                                           \
        if (!(expr)) {                                                                                             \
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"XCTAssertTrue failed: %s", #expr]);  \
        }                                                                                                          \
    } while (0)

#define XCTAssertFalse(expr, ...)                                                                                   \
    do {                                                                                                            \
        if ((expr)) {                                                                                               \
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"XCTAssertFalse failed: %s", #expr]);  \
        }                                                                                                           \
    } while (0)

#define XCTAssertNil(expr, ...)                                                                                                   \
    do {                                                                                                                          \
        id _v = (expr);                                                                                                           \
        if (_v != nil) {                                                                                                          \
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"XCTAssertNil failed: %s was %@", #expr, _v]);       \
        }                                                                                                                         \
    } while (0)

#define XCTAssertNotNil(expr, ...)                                                                                  \
    do {                                                                                                            \
        id _v = (expr);                                                                                             \
        if (_v == nil) {                                                                                            \
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"XCTAssertNotNil failed: %s", #expr]); \
        }                                                                                                           \
    } while (0)

#define XCTAssertEqual(a, b, ...)                                                                                                              \
    do {                                                                                                                                       \
        auto _a = (a);                                                                                                                         \
        auto _b = (b);                                                                                                                         \
        if (!(_a == _b)) {                                                                                                                     \
            CLTRecordFailure(__FILE__, __LINE__,                                                                                               \
                             [NSString stringWithFormat:@"XCTAssertEqual failed: (%s = %lld) != (%s = %lld)", #a, (long long)_a, #b, (long long)_b]); \
        }                                                                                                                                      \
    } while (0)

#define XCTAssertGreaterThan(a, b, ...)                                                                                                              \
    do {                                                                                                                                             \
        auto _a = (a);                                                                                                                               \
        auto _b = (b);                                                                                                                               \
        if (!(_a > _b)) {                                                                                                                            \
            CLTRecordFailure(__FILE__, __LINE__,                                                                                                     \
                             [NSString stringWithFormat:@"XCTAssertGreaterThan failed: (%s = %lld) <= (%s = %lld)", #a, (long long)_a, #b, (long long)_b]); \
        }                                                                                                                                            \
    } while (0)

#define XCTAssertLessThan(a, b, ...)                                                                                                              \
    do {                                                                                                                                          \
        auto _a = (a);                                                                                                                            \
        auto _b = (b);                                                                                                                            \
        if (!(_a < _b)) {                                                                                                                         \
            CLTRecordFailure(__FILE__, __LINE__,                                                                                                  \
                             [NSString stringWithFormat:@"XCTAssertLessThan failed: (%s = %lld) >= (%s = %lld)", #a, (long long)_a, #b, (long long)_b]); \
        }                                                                                                                                         \
    } while (0)

#define XCTAssertEqualObjects(a, b, ...)                                                                                              \
    do {                                                                                                                              \
        id _a = (a);                                                                                                                  \
        id _b = (b);                                                                                                                  \
        if (_a != _b && ![_a isEqual:_b]) {                                                                                           \
            CLTRecordFailure(__FILE__, __LINE__,                                                                                      \
                             [NSString stringWithFormat:@"XCTAssertEqualObjects failed: (%@) is not equal to (%@)", _a, _b]);         \
        }                                                                                                                             \
    } while (0)

#define XCTAssertNotEqualObjects(a, b, ...)                                                                                      \
    do {                                                                                                                         \
        id _a = (a);                                                                                                             \
        id _b = (b);                                                                                                             \
        if (_a == _b || [_a isEqual:_b]) {                                                                                       \
            CLTRecordFailure(__FILE__, __LINE__,                                                                                 \
                             [NSString stringWithFormat:@"XCTAssertNotEqualObjects failed: both equal (%@)", _a]);               \
        }                                                                                                                        \
    } while (0)

#define XCTAssertNoThrow(expr, ...)                                                                                                   \
    do {                                                                                                                              \
        @try {                                                                                                                        \
            (void)(expr);                                                                                                             \
        } @catch (id _exc) {                                                                                                          \
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"XCTAssertNoThrow failed: threw %@", _exc]);             \
        }                                                                                                                             \
    } while (0)
