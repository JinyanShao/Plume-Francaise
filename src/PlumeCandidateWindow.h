#import <Cocoa/Cocoa.h>

@interface PlumeCandidatePanel : NSObject

+ (instancetype)sharedPanel;

@property(nonatomic, readonly) BOOL isPanelVisible;
@property(nonatomic, copy) void (^onSelectCandidate)(NSString *candidate);
@property(nonatomic, copy) void (^onPageDelta)(NSInteger delta);

- (void)showCandidates:(NSArray<NSString *> *)candidates
         selectedIndex:(NSInteger)selectedIndex
            showDigits:(BOOL)showDigits
     autoCommitDefault:(BOOL)autoCommitDefault
             forClient:(id)client;

- (void)hidePanel;

@end

@interface PlumeGrammarPillPanel : NSObject

+ (instancetype)sharedPill;

@property(nonatomic, readonly) BOOL isPillVisible;
@property(nonatomic, copy) void (^onAccept)(void);
@property(nonatomic, copy) void (^onDismiss)(void);

- (void)showSuggestion:(NSString *)suggestion
                reason:(NSString *)reason
             forClient:(id)client;

- (void)hidePill;

@end
