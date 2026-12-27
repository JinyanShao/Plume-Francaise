#import <Cocoa/Cocoa.h>
#import <InputMethodKit/InputMethodKit.h>

#import "ConversionEngine.h"

extern NSString *const PlumeKeyboardLayoutDidChangeNotification;

@interface InputController : IMKInputController {
    NSMutableString *_composedBuffer;
    NSMutableString *_originalBuffer;
    NSInteger _insertionIndex;
    NSInteger _currentCandidateIndex;
    NSMutableArray *_candidates;
    id _currentClient;
    NSUInteger _lastModifiers;
    NSEventType _lastEventType;
    NSMutableArray<NSString *> *_recentWords;
    NSMutableString *_recentDirectDigits;
    NSString *_lastCommittedSurfaceWord;
    NSString *_lastCommittedRawOutput;
    UInt32 _deadKeyState;
    BOOL _hasNavigatedCandidates;
    BOOL _autoCommitDefault;
    NSString *_candidatesSnapshotInput;
    BOOL _swallowNextSpaceAfterPunctuation;
    BOOL _sawTechnicalCharInSegment;
    BOOL _inTechnicalLine;
    BOOL _didOverrideKeyboardLayout;
    BOOL _isCommittingText;
    BOOL _deactivatedDuringCommit;
    BOOL _suppressGrammarPillForCommit;
    NSString *_preOverrideKeyboardLayoutID;
    NSString *_pendingUndoRawInput;
    NSString *_pendingUndoCommittedOutput;
    NSString *_pendingUndoCleanWord;
    NSString *_pendingUndoArticleSuppressionKey;
    NSString *_pendingUndoLedgerRawWord;
    NSString *_pendingUndoReplacedPrefix;
    NSDictionary<NSString *, NSString *> *_pendingGrammarSuggestion;
}

+ (instancetype)activeController;
+ (void)showOnboardingTips;
+ (void)dismissOnboardingTips;
+ (void)openInitialSetupIfNeeded;

- (NSMutableString *)composedBuffer;
- (void)setComposedBuffer:(NSString *)string;
- (NSMutableString *)originalBuffer;
- (void)originalBufferAppend:(NSString *)string client:(id)sender;
- (void)setOriginalBuffer:(NSString *)string;
- (NSString *)recentContext;
- (void)recordCommittedWord:(NSString *)word;
- (void)resetContext;
- (void)applyKeyboardLayoutForClient:(id)sender;
- (NSDictionary<NSString *, NSString *> *)pendingGrammarSuggestion;
- (void)showOnboardingBanner;

@end
