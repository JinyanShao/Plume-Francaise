#import "ConversionEngine.h"
#import "InputApplicationDelegate.h"
#import "WebServer.h"
#import <Cocoa/Cocoa.h>
#import <InputMethodKit/InputMethodKit.h>
#import <XCTest/XCTest.h>
#import <objc/runtime.h>

NSUserDefaults *preference;
ConversionEngine *engine;
IMKCandidates *sharedCandidates;

NSInteger gCLTTestFailureCount = 0;
static NSInteger gCurrentMethodFailures = 0;

void CLTRecordFailure(const char *file, int line, NSString *message) {
    gCLTTestFailureCount++;
    gCurrentMethodFailures++;
    fprintf(stderr, "  [FAIL] %s:%d: %s\n", file, line, message.UTF8String);
}

@implementation XCTestExpectation
- (instancetype)initWithDescription:(NSString *)desc {
    self = [super init];
    if (self) {
        _expectationDescription = [desc copy];
    }
    return self;
}
- (void)fulfill {
    self.fulfilled = YES;
}
@end

@implementation XCTestCase
- (void)setUp {}
- (void)tearDown {}
- (XCTestExpectation *)expectationWithDescription:(NSString *)description {
    return [[XCTestExpectation alloc] initWithDescription:description];
}
- (void)waitForExpectations:(NSArray<XCTestExpectation *> *)expectations timeout:(NSTimeInterval)seconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        BOOL allDone = YES;
        for (XCTestExpectation *exp in expectations) {
            if (!exp.fulfilled) {
                allDone = NO;
                break;
            }
        }
        if (allDone)
            return;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
    for (XCTestExpectation *exp in expectations) {
        if (!exp.fulfilled) {
            CLTRecordFailure(__FILE__, __LINE__, [NSString stringWithFormat:@"Timed out waiting for expectation: %@", exp.expectationDescription]);
        }
    }
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *suiteName = @"PlumeFrancaiseIsolatedTests";
        preference = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
        [preference removePersistentDomainForName:suiteName];
        [preference registerDefaults:@{
            @"commitWordWithSpace" : @YES,
            @"genderAgreement" : @"unspecified",
            @"keyboardLayout" : @"us",
            @"learnerMode" : @YES,
            @"hasCompletedInitialSetup" : @YES,
        }];

        engine = [ConversionEngine sharedEngine];
        [[WebServer sharedServer] start];

        int numClasses = objc_getClassList(NULL, 0);
        NSMutableArray<Class> *testClasses = [NSMutableArray array];
        if (numClasses > 0) {
            Class *classes = (Class *)malloc(sizeof(Class) * numClasses);
            numClasses = objc_getClassList(classes, numClasses);
            for (int i = 0; i < numClasses; i++) {
                Class cls = classes[i];
                Class sup = class_getSuperclass(cls);
                while (sup) {
                    if (sup == [XCTestCase class]) {
                        [testClasses addObject:cls];
                        break;
                    }
                    sup = class_getSuperclass(sup);
                }
            }
            free(classes);
        }

        [testClasses sortUsingComparator:^NSComparisonResult(Class a, Class b) {
            return [NSStringFromClass(a) compare:NSStringFromClass(b)];
        }];

        NSInteger totalTests = 0;
        for (Class cls in testClasses) {
            unsigned int methodCount = 0;
            Method *methods = class_copyMethodList(cls, &methodCount);
            NSMutableArray<NSString *> *selectors = [NSMutableArray array];
            for (unsigned int m = 0; m < methodCount; m++) {
                NSString *name = NSStringFromSelector(method_getName(methods[m]));
                if ([name hasPrefix:@"test"] && method_getNumberOfArguments(methods[m]) == 2) {
                    [selectors addObject:name];
                }
            }
            free(methods);
            [selectors sortUsingSelector:@selector(compare:)];

            printf("Test Suite '%s' started.\n", NSStringFromClass(cls).UTF8String);
            for (NSString *selName in selectors) {
                @autoreleasepool {
                    totalTests++;
                    gCurrentMethodFailures = 0;
                    XCTestCase *instance = [[cls alloc] init];
                    [instance setUp];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    [instance performSelector:NSSelectorFromString(selName)];
#pragma clang diagnostic pop
                    [instance tearDown];
                    printf("  [%s] -[%s %s]\n",
                           gCurrentMethodFailures == 0 ? "PASS" : "FAIL",
                           NSStringFromClass(cls).UTF8String,
                           selName.UTF8String);
                }
            }
        }

        printf("\nExecuted %ld tests, with %ld failures.\n", (long)totalTests, (long)gCLTTestFailureCount);
        return gCLTTestFailureCount == 0 ? 0 : 1;
    }
}
