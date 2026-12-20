#import <Foundation/Foundation.h>

@interface WebServer : NSObject

@property(atomic, readonly) NSUInteger port;

+ (instancetype)sharedServer;

- (void)start;

@end
