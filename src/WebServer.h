#import <Foundation/Foundation.h>

@interface WebServer : NSObject

@property(nonatomic, readonly) NSUInteger port;

+ (instancetype)sharedServer;

- (void)start;

@end
