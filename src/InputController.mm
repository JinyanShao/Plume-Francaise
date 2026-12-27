#import <AppKit/NSSpellChecker.h>
#import <Carbon/Carbon.h>
#import <CoreServices/CoreServices.h>
#import <QuartzCore/QuartzCore.h>

#import "InputApplicationDelegate.h"
#import "InputController.h"
#import "PlumeCandidateWindow.h"
#import "WebServer.h"

extern IMKCandidates *sharedCandidates;
extern NSUserDefaults *preference;
extern ConversionEngine *engine;

NSString *const PlumeKeyboardLayoutDidChangeNotification = @"PlumeKeyboardLayoutDidChangeNotification";

#define MAX_RECENT_WORDS 4

typedef NSInteger KeyCode;
static const KeyCode KEY_RETURN = 36,
                     KEY_TAB = 48,
                     KEY_SPACE = 49,
                     KEY_DELETE = 51,
                     KEY_ESC = 53,
                     KEY_KEYPAD_ENTER = 76,
                     KEY_HOME = 115,
                     KEY_PAGE_UP = 116,
                     KEY_FORWARD_DELETE = 117,
                     KEY_END = 119,
                     KEY_PAGE_DOWN = 121,
                     KEY_ARROW_LEFT = 123,
                     KEY_ARROW_RIGHT = 124,
                     KEY_ARROW_DOWN = 125,
                     KEY_ARROW_UP = 126;

static __weak InputController *sActiveController = nil;

static BOOL IsFrenchInputLetter(unichar ch) {
    if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z'))
        return YES;
    if (ch >= 0x00C0 && ch <= 0x024F) {
        return [[NSCharacterSet letterCharacterSet] characterIsMember:ch];
    }
    return NO;
}

static BOOL IsReverseLookupQueryChar(unichar ch) {
    return IsFrenchInputLetter(ch) || (ch >= 0x4E00 && ch <= 0x9FFF);
}

static BOOL IsTechnicalLiteralPunctuation(NSString *punctuation) {
    static NSSet *technical;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        technical = [NSSet setWithArray:@[ @"@", @"/", @"\\", @"_", @"~", @"+", @"=", @"*", @"<", @">", @"|", @"^", @"{", @"}", @"&" ]];
    });
    return [technical containsObject:punctuation];
}

static BOOL IsClosingDelimiter(NSString *punctuation) {
    static NSSet *closers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        closers = [NSSet setWithArray:@[ @")", @"]", @"}", @"\"", @"»", @"!", @"?", @".", @";", @":" ]];
    });
    return [closers containsObject:punctuation];
}

static BOOL IsURISchemeOrHostPrefix(NSString *input) {
    static NSSet *schemes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        schemes = [NSSet setWithArray:@[ @"http", @"https", @"mailto", @"file", @"ftp", @"ssh", @"localhost" ]];
    });
    return [schemes containsObject:input.lowercaseString];
}

static BOOL HasMixedInternalCamelCase(NSString *input) {
    if (input.length < 2)
        return NO;
    NSCharacterSet *upper = [NSCharacterSet uppercaseLetterCharacterSet];
    NSCharacterSet *lower = [NSCharacterSet lowercaseLetterCharacterSet];
    BOOL sawLower = NO;
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar ch = [input characterAtIndex:i];
        if ([lower characterIsMember:ch]) {
            sawLower = YES;
        } else if (i > 0 && sawLower && [upper characterIsMember:ch]) {
            return YES;
        }
    }
    return NO;
}

static BOOL IsNonSentenceEndingAbbreviation(NSString *word) {
    static NSSet *abbreviations;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        abbreviations = [NSSet setWithArray:@[
            @"m", @"mme", @"mmes", @"mlle", @"mlles", @"dr", @"mgr", @"pr",
            @"st", @"ste", @"etc", @"cf", @"ex", @"env", @"av", @"ap", @"p", @"tel", @"tél"
        ]];
    });
    NSString *cleaned = [[word lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet punctuationCharacterSet]];
    return [abbreviations containsObject:cleaned];
}

// Resolves French ordinal suffixes when digits were just typed directly before letters
// (e.g. "1" + "er" -> "er", "1" + "ere"/"ère" -> "re", "2" + "eme"/"ème" -> "e", "21" + "eme" -> "e").
static NSArray<NSString *> *OrdinalSuffixCandidatesForDigits(NSString *digits, NSString *rawSuffix, ConversionEngine *convEngine) {
    if (digits.length == 0 || rawSuffix.length == 0)
        return nil;
    NSString *norm = [convEngine normalizeFrenchText:rawSuffix];
    if ([digits isEqualToString:@"1"]) {
        if ([norm isEqualToString:@"er"])
            return @[ @"er" ];
        if ([norm isEqualToString:@"ers"])
            return @[ @"ers" ];
        if ([norm isEqualToString:@"re"] || [norm isEqualToString:@"ere"])
            return @[ @"re" ];
        if ([norm isEqualToString:@"res"] || [norm isEqualToString:@"eres"])
            return @[ @"res" ];
        return nil;
    }
    if ([digits isEqualToString:@"2"]) {
        if ([norm isEqualToString:@"nd"])
            return @[ @"nd" ];
        if ([norm isEqualToString:@"nde"])
            return @[ @"nde" ];
    }
    if ([norm isEqualToString:@"e"] || [norm isEqualToString:@"eme"])
        return @[ @"e" ];
    if ([norm isEqualToString:@"es"] || [norm isEqualToString:@"emes"])
        return @[ @"es" ];
    return nil;
}

static NSDictionary<NSString *, NSString *> *KeyboardLayoutIdentifierMap(void) {
    static NSDictionary<NSString *, NSString *> *layoutMap;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        layoutMap = @{
            @"us" : @"com.apple.keylayout.US",
            @"french" : @"com.apple.keylayout.French",
            @"french-pc" : @"com.apple.keylayout.French-PC",
            @"swiss-french" : @"com.apple.keylayout.SwissFrench",
            @"canadian-french" : @"com.apple.keylayout.CanadianFrench-PC",
        };
    });
    return layoutMap;
}

@interface InputController ()

- (void)showIMEPreferences:(id)sender;
- (void)clickAbout:(NSMenuItem *)sender;
- (void)toggleCommitWordWithSpace:(id)sender;
- (void)toggleLearnerMode:(id)sender;
- (void)toggleAssistivePaused:(id)sender;
- (void)showTipsCard:(id)sender;
- (void)selectGenderAgreement:(id)sender;
- (void)selectKeyboardLayout:(id)sender;
- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender;
- (BOOL)isFrenchApostrophe:(NSString *)characters;

@end

static BOOL ShouldCommitWordWithSpace(void) {
    if (!preference || [preference objectForKey:@"commitWordWithSpace"] == nil)
        return YES;
    return [preference boolForKey:@"commitWordWithSpace"];
}

static BOOL IsInitialSetupCompleted(void) {
    if (!preference)
        return YES;
    if ([preference objectForKey:@"hasCompletedInitialSetup"] == nil)
        return NO;
    return [preference boolForKey:@"hasCompletedInitialSetup"];
}

static BOOL IsAssistanceInactive(void) {
    if (!preference)
        return NO;
    return [preference boolForKey:@"assistivePaused"] || !IsInitialSetupCompleted();
}

static BOOL IsDigitAppendedToInput(NSString *cleanText, NSString *original) {
    if (cleanText.length <= original.length || ![cleanText hasPrefix:original])
        return NO;
    NSString *suffix = [cleanText substringFromIndex:original.length];
    return [[suffix stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]] length] == 0;
}

@implementation InputController

+ (instancetype)activeController {
    return sActiveController;
}

- (instancetype)initWithServer:(IMKServer *)server delegate:(id)delegate client:(id)inputClient {
    self = [super initWithServer:server delegate:delegate client:inputClient];
    if (self) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleKeyboardLayoutChanged:)
                                                     name:PlumeKeyboardLayoutDidChangeNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleKeyboardLayoutChanged:(NSNotification *)note {
    if (sActiveController == self && _currentClient) {
        [self applyKeyboardLayoutForClient:_currentClient];
    }
}

- (BOOL)ownsSharedCandidates {
    return sActiveController == nil || sActiveController == self;
}

// Translates dead-key sequences (such as AZERTY ^/¨ or US Option+i/e/u/n/`) via UCKeyTranslate
// so composing "fête" or "naïf" with physical dead keys never prematurely commits or breaks preedit.
- (NSString *)translateDeadKeyEvent:(NSEvent *)event consumedAsDeadKeyPrefix:(BOOL *)consumedPrefix {
    if (consumedPrefix)
        *consumedPrefix = NO;

    NSString *layoutPref = [preference stringForKey:@"keyboardLayout"] ?: @"system";
    NSString *targetLayoutID = KeyboardLayoutIdentifierMap()[layoutPref];
    TISInputSourceRef layoutSource = NULL;

    if (targetLayoutID) {
        NSDictionary *filter = @{ (__bridge NSString *)kTISPropertyInputSourceID : targetLayoutID };
        CFArrayRef list = TISCreateInputSourceList((__bridge CFDictionaryRef)filter, true);
        if (list && CFArrayGetCount(list) > 0) {
            layoutSource = (TISInputSourceRef)CFRetain(CFArrayGetValueAtIndex(list, 0));
        }
        if (list)
            CFRelease(list);
    }
    if (!layoutSource) {
        layoutSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
        if (!layoutSource)
            layoutSource = TISCopyCurrentKeyboardLayoutInputSource();
    }
    if (!layoutSource)
        return nil;

    CFDataRef layoutData = (CFDataRef)TISGetInputSourceProperty(layoutSource, kTISPropertyUnicodeKeyLayoutData);
    if (!layoutData) {
        CFRelease(layoutSource);
        return nil;
    }

    const UCKeyboardLayout *keyboardLayout = (const UCKeyboardLayout *)CFDataGetBytePtr(layoutData);
    NSEventModifierFlags flags = event.modifierFlags;
    UInt32 carbonMods = 0;
    if (flags & NSEventModifierFlagShift)
        carbonMods |= shiftKey;
    if (flags & NSEventModifierFlagOption)
        carbonMods |= optionKey;
    if (flags & NSEventModifierFlagCapsLock)
        carbonMods |= alphaLock;
    UInt32 modifierKeyState = (carbonMods >> 8) & 0xFF;

    UniChar chars[8];
    UniCharCount actualLength = 0;
    OSStatus status = UCKeyTranslate(keyboardLayout,
                                     event.keyCode,
                                     kUCKeyActionDown,
                                     modifierKeyState,
                                     LMGetKbdType(),
                                     kUCKeyTranslateNoDeadKeysMask & 0,
                                     &_deadKeyState,
                                     8,
                                     &actualLength,
                                     chars);
    CFRelease(layoutSource);
    if (status != noErr) {
        _deadKeyState = 0;
        return nil;
    }
    if (actualLength == 0 && _deadKeyState != 0) {
        if (consumedPrefix)
            *consumedPrefix = YES;
        return @"";
    }
    if (actualLength > 0) {
        return [NSString stringWithCharacters:chars length:actualLength];
    }
    return nil;
}

- (NSUInteger)recognizedEvents:(id)sender {
    return NSEventMaskKeyDown;
}

- (BOOL)handleEvent:(NSEvent *)event client:(id)sender {
    NSUInteger modifiers = event.modifierFlags;
    BOOL handled = NO;
    switch (event.type) {
    case NSEventTypeKeyDown: {
        _currentClient = sender;
        sActiveController = self;
        BOOL hasBufferedText = [self originalBuffer].length > 0;
        if (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
            _deadKeyState = 0;
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            [self resetContext];
            _swallowNextSpaceAfterPunctuation = NO;
            _lastModifiers = modifiers;
            _lastEventType = event.type;
            return NO;
        }

        if (IsAssistanceInactive()) {
            _deadKeyState = 0;
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            [self hidePalettes];
            if (!IsInitialSetupCompleted()) {
                [InputController openInitialSetupIfNeeded];
            }
            _lastModifiers = modifiers;
            _lastEventType = event.type;
            return NO;
        }

        // Handle Option dead-key prefixes (e.g. Option+i for ^, Option+e for ´, Option+u for ¨)
        // and actively pending dead-key states without breaking composition.
        if (_deadKeyState != 0 || ((modifiers & NSEventModifierFlagOption) && event.characters.length == 0)) {
            KeyCode kc = event.keyCode;
            if (kc == KEY_DELETE || kc == KEY_ESC ||
                kc == KEY_RETURN || kc == KEY_KEYPAD_ENTER || kc == KEY_TAB ||
                kc == KEY_ARROW_LEFT || kc == KEY_ARROW_RIGHT ||
                kc == KEY_ARROW_UP || kc == KEY_ARROW_DOWN ||
                kc == KEY_HOME || kc == KEY_END ||
                kc == KEY_PAGE_UP || kc == KEY_PAGE_DOWN) {
                _deadKeyState = 0;
                _lastModifiers = modifiers;
                _lastEventType = event.type;
                if (!hasBufferedText && (kc == KEY_DELETE || kc == KEY_ESC)) {
                    [self hidePalettes];
                    return YES;
                }
                return [self onKeyEvent:event client:sender];
            }
            BOOL isDeadPrefix = NO;
            NSString *composed = [self translateDeadKeyEvent:event consumedAsDeadKeyPrefix:&isDeadPrefix];
            if (isDeadPrefix) {
                _lastModifiers = modifiers;
                _lastEventType = event.type;
                return YES;
            }
            if (composed.length > 0) {
                BOOL allLetters = YES;
                for (NSUInteger i = 0; i < composed.length; i++) {
                    if (!IsFrenchInputLetter([composed characterAtIndex:i])) {
                        allLetters = NO;
                        break;
                    }
                }
                _currentClient = sender;
                sActiveController = self;
                if ([sender respondsToSelector:@selector(bundleIdentifier)]) {
                    engine.activeScene = [ConversionEngine sceneForBundleIdentifier:[sender bundleIdentifier]];
                }
                _swallowNextSpaceAfterPunctuation = NO;
                if (allLetters) {
                    [self originalBufferAppend:composed client:sender];
                    [self refreshCandidateWindow];
                } else {
                    if (hasBufferedText) {
                        [self commitComposition:sender];
                    }
                    [self performClientInsertText:composed replacementRange:NSMakeRange(NSNotFound, NSNotFound) client:sender];
                }
                _lastModifiers = modifiers;
                _lastEventType = event.type;
                return YES;
            }
        }

        if (modifiers & NSEventModifierFlagOption) {
            NSString *chars = event.characters;
            if (chars.length == 1) {
                unichar ch = [chars characterAtIndex:0];
                BOOL isFunctionPUA = (ch >= 0xF700 && ch <= 0xF8FF);
                BOOL isPrintableOptChar = !isFunctionPUA &&
                    (IsFrenchInputLetter(ch) ||
                     [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch] ||
                     [[NSCharacterSet punctuationCharacterSet] characterIsMember:ch] ||
                     [[NSCharacterSet symbolCharacterSet] characterIsMember:ch]);
                if (isPrintableOptChar) {
                    handled = [self onKeyEvent:event client:sender];
                    break;
                }
            }
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            _recentDirectDigits = nil;
            _swallowNextSpaceAfterPunctuation = NO;
            _lastModifiers = modifiers;
            _lastEventType = event.type;
            return NO;
        }

        handled = [self onKeyEvent:event client:sender];
        break;
    }
    default:
        break;
    }

    _lastModifiers = modifiers;
    _lastEventType = event.type;
    return handled;
}

- (void)refreshCandidateWindow {
    if (![self ownsSharedCandidates])
        return;
    [self ensureCandidatesUpToDate];
    NSString *originalInput = [self originalBuffer];

    if (originalInput.length == 0 && _pendingGrammarSuggestion != nil && engine.activeScene != PlumeInputSceneCode) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
        if ([sharedCandidates isVisible]) {
            [sharedCandidates hide];
        }
        [PlumeGrammarPillPanel sharedPill].onAccept = ^{
            InputController *active = [InputController activeController];
            if (active) {
                [active tryApplyPendingGrammarSuggestionWithClient:active->_currentClient];
            }
        };
        [PlumeGrammarPillPanel sharedPill].onDismiss = ^{
            InputController *active = [InputController activeController];
            if (active) {
                active->_pendingGrammarSuggestion = nil;
            }
        };
        [[PlumeGrammarPillPanel sharedPill] showSuggestion:_pendingGrammarSuggestion[@"suggestion"]
                                                    reason:_pendingGrammarSuggestion[@"reason"]
                                                 forClient:_currentClient];
        return;
    }

    [[PlumeGrammarPillPanel sharedPill] hidePill];
    if (_candidates.count == 0 ||
        (_candidates.count == 1 && [_candidates.firstObject isEqualToString:originalInput])) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
        if ([sharedCandidates isVisible]) {
            [sharedCandidates hide];
        }
        return;
    }

    NSArray<NSString *> *annotated = [engine annotatedDisplayCandidatesForCandidates:_candidates
                                                                      originalInput:originalInput
                                                                            context:[self recentContext]];
    BOOL showDigits = YES;
    NSInteger selectedIdx = MAX(_currentCandidateIndex - 1, 0);
    [PlumeCandidatePanel sharedPanel].onSelectCandidate = ^(NSString *clickedRaw) {
        InputController *active = [InputController activeController];
        if (active) {
            NSAttributedString *attr = [[NSAttributedString alloc] initWithString:clickedRaw];
            [active candidateSelected:attr];
        } else {
            [[PlumeCandidatePanel sharedPanel] hidePanel];
        }
    };
    [PlumeCandidatePanel sharedPanel].onPageDelta = ^(NSInteger delta) {
        InputController *active = [InputController activeController];
        if (!active || active->_candidates.count == 0)
            return;
        active->_hasNavigatedCandidates = YES;
        NSInteger step = delta * 9;
        NSInteger nextIdx = active->_currentCandidateIndex + step;
        if (nextIdx < 1)
            nextIdx = 1;
        if (nextIdx > (NSInteger)active->_candidates.count)
            nextIdx = (NSInteger)active->_candidates.count;
        active->_currentCandidateIndex = nextIdx;
        NSString *selCand = active->_candidates[nextIdx - 1];
        [active setComposedBuffer:selCand];
        [active showPreeditString:selCand];
        [active refreshCandidateWindow];
    };
    [[PlumeCandidatePanel sharedPanel] showCandidates:annotated
                                        selectedIndex:selectedIdx
                                           showDigits:showDigits
                                    autoCommitDefault:_autoCommitDefault
                                            forClient:_currentClient];
}

- (void)ensureCandidatesUpToDate {
    NSString *originalInput = [self originalBuffer];
    if (originalInput.length == 0) {
        _candidates = [[NSMutableArray alloc] init];
        _autoCommitDefault = NO;
        _candidatesSnapshotInput = @"";
        return;
    }
    if (![_candidatesSnapshotInput isEqualToString:originalInput] || !_candidates) {
        NSArray<NSString *> *ordinalCandidates = OrdinalSuffixCandidatesForDigits(_recentDirectDigits, originalInput, engine);
        if (ordinalCandidates.count > 0) {
            NSMutableArray *merged = [NSMutableArray arrayWithArray:ordinalCandidates];
            if (![merged containsObject:originalInput])
                [merged addObject:originalInput];
            _candidates = merged;
            _autoCommitDefault = YES;
            _candidatesSnapshotInput = [originalInput copy];
            return;
        }

        BOOL autoCommit = NO;
        NSArray *list = [engine getFrenchCandidates:originalInput
                                            context:[self recentContext]
                                  autoCommitDefault:&autoCommit];
        if (HasMixedInternalCamelCase(originalInput)) {
            autoCommit = NO;
        }
        _candidates = [NSMutableArray arrayWithArray:list];
        _autoCommitDefault = autoCommit;
        _candidatesSnapshotInput = [originalInput copy];
        _currentCandidateIndex = 1;
        _hasNavigatedCandidates = NO;
    }
}

- (NSString *)resolvedTextForAutoCommitWithLearning:(BOOL *)shouldLearn {
    NSString *original = [[self originalBuffer] copy];
    if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
        if (shouldLearn)
            *shouldLearn = YES;
        return [[self composedBuffer] copy];
    }
    [self ensureCandidatesUpToDate];
    if (shouldLearn)
        *shouldLearn = NO;
    if (_autoCommitDefault && _candidates.count > 0) {
        return [_candidates.firstObject copy];
    }
    return original;
}

- (void)performClientInsertText:(NSString *)text
               replacementRange:(NSRange)range
                         client:(id)targetClient {
    if (!targetClient)
        return;
    BOOL wasCommitting = _isCommittingText;
    _isCommittingText = YES;
    @try {
        [targetClient insertText:text replacementRange:range];
    } @finally {
        _isCommittingText = wasCommitting;
    }
}

- (BOOL)tryApplyPrecedingArticleCorrectionForWord:(NSString *)cleanWord
                                    originalInput:(NSString *)original
                                   trailingSuffix:(NSString *)trailingSuffix
                                           client:(id)targetClient {
    if (_lastCommittedSurfaceWord.length == 0 || _lastCommittedRawOutput.length == 0 ||
        ![_lastCommittedRawOutput hasSuffix:@" "] || !targetClient) {
        return NO;
    }

    NSDictionary *correction = [engine articleCorrectionForInput:original
                                                         context:[self recentContext]
                                                   precedingWord:_lastCommittedSurfaceWord
                                                  resolvedTarget:cleanWord];
    if (!correction)
        return NO;

    NSString *prep = correction[@"precedingPrep"];
    NSString *expectedPrevText = (prep.length > 0)
        ? [NSString stringWithFormat:@"%@ %@", prep, _lastCommittedRawOutput]
        : _lastCommittedRawOutput;
    NSUInteger prevLen = expectedPrevText.length;
    BOOL supportsStringFromRange = [targetClient respondsToSelector:@selector(stringFromRange:actualRange:)];
    NSRange replaceRange = NSMakeRange(NSNotFound, 0);

    if (![targetClient respondsToSelector:@selector(selectedRange)]) {
        return NO;
    }
    NSRange marked = [targetClient respondsToSelector:@selector(markedRange)]
        ? [targetClient markedRange]
        : NSMakeRange(NSNotFound, 0);
    NSRange sel = [targetClient selectedRange];

    NSUInteger anchorLoc = (marked.location != NSNotFound && marked.length > 0)
        ? marked.location
        : sel.location;
    if (anchorLoc == NSNotFound || anchorLoc < prevLen) {
        // Retry with single-determiner range if prep token wasn't directly contiguous
        if (prep.length > 0 && anchorLoc != NSNotFound && anchorLoc >= _lastCommittedRawOutput.length) {
            prep = @"";
            expectedPrevText = _lastCommittedRawOutput;
            prevLen = expectedPrevText.length;
        } else {
            return NO;
        }
    }

    NSRange candidateRange = NSMakeRange(anchorLoc - prevLen, prevLen);
    if (supportsStringFromRange) {
        NSRange actual = NSMakeRange(NSNotFound, 0);
        NSString *precedingText = [targetClient stringFromRange:candidateRange actualRange:&actual];
        BOOL matchedDirect = (precedingText && [precedingText isEqualToString:expectedPrevText]);
        if (!matchedDirect && prep.length > 0 && anchorLoc >= _lastCommittedRawOutput.length) {
            prep = @"";
            expectedPrevText = _lastCommittedRawOutput;
            prevLen = expectedPrevText.length;
            candidateRange = NSMakeRange(anchorLoc - prevLen, prevLen);
            actual = NSMakeRange(NSNotFound, 0);
            precedingText = [targetClient stringFromRange:candidateRange actualRange:&actual];
            matchedDirect = (precedingText && [precedingText isEqualToString:expectedPrevText]);
        }
        if (matchedDirect) {
            replaceRange = (actual.location != NSNotFound && actual.length > 0) ? actual : candidateRange;
        } else if (original.length > 0 && sel.location != NSNotFound && sel.location >= prevLen + original.length) {
            NSRange stalePrevRange = NSMakeRange(sel.location - original.length - prevLen, prevLen);
            NSRange stalePreeditRange = NSMakeRange(sel.location - original.length, original.length);
            NSRange actualPrev = NSMakeRange(NSNotFound, 0);
            NSRange actualPreedit = NSMakeRange(NSNotFound, 0);
            NSString *stalePrevText = [targetClient stringFromRange:stalePrevRange actualRange:&actualPrev];
            NSString *stalePreeditText = [targetClient stringFromRange:stalePreeditRange actualRange:&actualPreedit];
            NSString *activePreedit = [ConversionEngine stripCandidateAnnotation:[self composedBuffer]];
            BOOL preeditMatches = stalePreeditText &&
                ([stalePreeditText isEqualToString:original] ||
                 (activePreedit.length > 0 && [stalePreeditText isEqualToString:activePreedit]));
            if (stalePrevText && [stalePrevText isEqualToString:expectedPrevText] && preeditMatches) {
                NSRange resolvedPrev = (actualPrev.location != NSNotFound && actualPrev.length > 0) ? actualPrev : stalePrevRange;
                NSUInteger preLen = (actualPreedit.location != NSNotFound && actualPreedit.length > 0) ? actualPreedit.length : original.length;
                replaceRange = NSMakeRange(resolvedPrev.location, resolvedPrev.length + preLen);
            } else {
                return NO;
            }
        } else {
            return NO;
        }
    } else {
        replaceRange = candidateRange;
    }

    // Clear active marked text only after confirming replacementRange so clients never
    // receive an orphaned empty compositionend when stringFromRange: fails.
    BOOL wasCommitting = _isCommittingText;
    _isCommittingText = YES;
    @try {
        if (marked.location != NSNotFound && [targetClient respondsToSelector:@selector(setMarkedText:selectionRange:replacementRange:)]) {
            [targetClient setMarkedText:@""
                         selectionRange:NSMakeRange(0, 0)
                       replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
        }

        NSString *combinedPhrase = correction[@"combinedPhrase"];
        if (prep.length == 0 && [correction[@"precedingPrep"] length] > 0) {
            // Recompute without prep contraction if precedingPrep was not contiguous
            NSDictionary *noPrepFix = [engine articleCorrectionForInput:original
                                                                 context:_lastCommittedSurfaceWord
                                                           precedingWord:_lastCommittedSurfaceWord
                                                          resolvedTarget:cleanWord];
            if (noPrepFix[@"combinedPhrase"]) {
                correction = noPrepFix;
                combinedPhrase = noPrepFix[@"combinedPhrase"];
            }
        }
        NSString *fullReplacement = [combinedPhrase stringByAppendingString:(trailingSuffix ?: @"")];
        NSString *rawCombinedInput = [NSString stringWithFormat:@"%@%@", expectedPrevText, original];

        NSUInteger poppedPrep = 0;
        if (prep.length > 0 && _recentWords.count >= 2) {
            [_recentWords removeObjectAtIndex:_recentWords.count - 2];
            poppedPrep = 1;
        }
        if (_recentWords.count > 0 && correction[@"correctedDeterminer"]) {
            _recentWords[_recentWords.count - 1] = correction[@"correctedDeterminer"];
        }
        [self recordCommittedWord:cleanWord];
        [self performClientInsertText:fullReplacement replacementRange:replaceRange client:targetClient];
        _lastCommittedSurfaceWord = [cleanWord copy];
        _lastCommittedRawOutput = [fullReplacement copy];
        _pendingUndoRawInput = [rawCombinedInput copy];
        _pendingUndoCommittedOutput = [fullReplacement copy];
        _pendingUndoCleanWord = [cleanWord copy];
        _pendingUndoArticleSuppressionKey = [correction[@"articleSuppressionKey"] copy];
        _pendingUndoLedgerRawWord = [original copy];
        _pendingUndoReplacedPrefix = [expectedPrevText copy];
        (void)poppedPrep;
        return YES;
    } @finally {
        _isCommittingText = wasCommitting;
    }
}

- (void)commitText:(NSString *)text
         withTrailingSpace:(BOOL)addSpace
            recordLearning:(BOOL)recordLearning
    allowArticleCorrection:(BOOL)allowArticleCorrection
                    client:(id)sender {
    NSString *original = [[self originalBuffer] copy];
    NSString *cleanText = [[ConversionEngine stripCandidateAnnotation:text] copy];
    if (cleanText.length == 0)
        cleanText = original;

    BOOL isReverseLookup = [original hasPrefix:@"?"];
    if (recordLearning && original.length > 0 && _recentDirectDigits.length == 0 && !isReverseLookup) {
        [engine recordWordSelection:cleanText forInput:original];
    }

    NSString *trailingSpace = @"";
    if (addSpace && cleanText.length > 0) {
        unichar lastChar = [cleanText characterAtIndex:cleanText.length - 1];
        BOOL isPureNumber = [[cleanText stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]] length] == 0;
        if (!isPureNumber && lastChar != '\'' && lastChar != 0x2019) {
            trailingSpace = @" ";
        }
    }

    id targetClient = sender ?: _currentClient ?: [self client];
    if (allowArticleCorrection && _recentDirectDigits.length == 0 && !isReverseLookup &&
        [self tryApplyPrecedingArticleCorrectionForWord:cleanText
                                          originalInput:original
                                         trailingSuffix:trailingSpace
                                                 client:targetClient]) {
        _recentDirectDigits = nil;
        _deadKeyState = 0;
        _swallowNextSpaceAfterPunctuation = NO;
        _sawTechnicalCharInSegment = NO;
        [self reset];
        return;
    }

    if (_recentDirectDigits.length > 0) {
        [self recordCommittedWord:[_recentDirectDigits stringByAppendingString:cleanText]];
    } else if (![cleanText isEqualToString:@"?"]) {
        [self recordCommittedWord:cleanText];
    }

    NSString *output = [cleanText stringByAppendingString:trailingSpace];
    BOOL hadDirectDigits = (_recentDirectDigits.length > 0);
    _recentDirectDigits = nil;
    _deadKeyState = 0;
    _swallowNextSpaceAfterPunctuation = NO;
    _sawTechnicalCharInSegment = NO;
    [self setOriginalBuffer:@""];
    [self setComposedBuffer:@""];
    _candidates = [[NSMutableArray alloc] init];
    if ([self ownsSharedCandidates]) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
    }
    [self performClientInsertText:output replacementRange:NSMakeRange(NSNotFound, NSNotFound) client:targetClient];
    _lastCommittedSurfaceWord = [cleanText copy];
    _lastCommittedRawOutput = [output copy];
    if (_deactivatedDuringCommit) {
        _deactivatedDuringCommit = NO;
        return;
    }

    if (original.length > 0 && !hadDirectDigits && !isReverseLookup &&
        ![cleanText isEqualToString:original] &&
        !IsDigitAppendedToInput(cleanText, original)) {
        _pendingUndoRawInput = [original copy];
        _pendingUndoCommittedOutput = [output copy];
        _pendingUndoCleanWord = [cleanText copy];
        _pendingUndoArticleSuppressionKey = nil;
        _pendingUndoLedgerRawWord = [original copy];
        _pendingUndoReplacedPrefix = nil;
        [engine recordCorrectionEventForRawInput:original
                                   correctedWord:cleanText
                                       errorType:([[engine normalizeFrenchText:cleanText] isEqualToString:[engine normalizeFrenchText:original]]
                                                     ? @"accent_or_elision"
                                                     : @"phonetic_or_spelling")];
    } else {
        _pendingUndoRawInput = nil;
        _pendingUndoCommittedOutput = nil;
        _pendingUndoCleanWord = nil;
        _pendingUndoArticleSuppressionKey = nil;
        _pendingUndoLedgerRawWord = nil;
        _pendingUndoReplacedPrefix = nil;
    }
    _pendingGrammarSuggestion = (!_suppressGrammarPillForCommit && engine.activeScene != PlumeInputSceneCode)
        ? [engine grammarSuggestionForSentenceTokens:_recentWords]
        : nil;
    [self reset];
    if (_pendingGrammarSuggestion != nil) {
        [self refreshCandidateWindow];
    }
}

- (void)commitText:(NSString *)text
    withTrailingSpace:(BOOL)addSpace
       recordLearning:(BOOL)recordLearning
               client:(id)sender {
    [self commitText:text
        withTrailingSpace:addSpace
           recordLearning:recordLearning
   allowArticleCorrection:YES
                   client:sender];
}

- (BOOL)onKeyEvent:(NSEvent *)event client:(id)sender {
    _currentClient = sender;
    sActiveController = self;
    if ([sender respondsToSelector:@selector(bundleIdentifier)]) {
        engine.activeScene = [ConversionEngine sceneForBundleIdentifier:[sender bundleIdentifier]];
    }
    if (IsAssistanceInactive()) {
        if ([self originalBuffer].length > 0) {
            [self commitComposition:sender];
        }
        [self hidePalettes];
        if (!IsInitialSetupCompleted()) {
            [InputController openInitialSetupIfNeeded];
        }
        return NO;
    }
    NSInteger keyCode = event.keyCode;
    NSString *characters = event.characters;

    NSString *bufferedText = [self originalBuffer];
    BOOL hasBufferedText = bufferedText && bufferedText.length > 0;

    if (keyCode == KEY_DELETE || keyCode == KEY_FORWARD_DELETE) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        if (hasBufferedText && keyCode == KEY_DELETE) {
            return [self deleteBackward:sender];
        }
        _pendingGrammarSuggestion = nil;
        if ([self ownsSharedCandidates]) {
            [[PlumeGrammarPillPanel sharedPill] hidePill];
        }
        // One-step atomic undo of the immediately preceding auto-correction on Backspace
        if (!hasBufferedText && keyCode == KEY_DELETE &&
            _pendingUndoCommittedOutput.length > 0 && _pendingUndoRawInput.length > 0) {
            BOOL reverted = NO;
            if ([sender respondsToSelector:@selector(selectedRange)] &&
                [sender respondsToSelector:@selector(stringFromRange:actualRange:)] &&
                [sender respondsToSelector:@selector(insertText:replacementRange:)]) {
                NSRange sel = [sender selectedRange];
                NSUInteger len = _pendingUndoCommittedOutput.length;
                if (sel.location != NSNotFound && sel.length == 0 && sel.location >= len) {
                    NSRange replaceRange = NSMakeRange(sel.location - len, len);
                    NSRange actualRange = NSMakeRange(NSNotFound, 0);
                    NSString *preceding = [sender stringFromRange:replaceRange actualRange:&actualRange];
                    if ([preceding isEqualToString:_pendingUndoCommittedOutput]) {
                        NSRange resolvedRange = (actualRange.location != NSNotFound && actualRange.length > 0) ? actualRange : replaceRange;
                        [self performClientInsertText:_pendingUndoRawInput replacementRange:resolvedRange client:sender];
                        NSString *suppressionKey = _pendingUndoArticleSuppressionKey.length > 0
                            ? _pendingUndoArticleSuppressionKey
                            : _pendingUndoRawInput;
                        NSString *ledgerRaw = _pendingUndoLedgerRawWord.length > 0
                            ? _pendingUndoLedgerRawWord
                            : _pendingUndoRawInput;
                        [engine recordAutoCorrectionRevertForInput:suppressionKey
                                                    committedTarget:_pendingUndoCleanWord];
                        [engine removeCorrectionEventForRawInput:ledgerRaw
                                                   correctedWord:_pendingUndoCleanWord];
                        [engine decrementWordSelection:_pendingUndoCleanWord forInput:ledgerRaw];
                        if (_pendingUndoReplacedPrefix.length > 0 && _recentWords.count > 0) {
                            [_recentWords removeLastObject];
                        }
                        reverted = YES;
                    }
                }
            }
            _pendingUndoRawInput = nil;
            _pendingUndoCommittedOutput = nil;
            _pendingUndoCleanWord = nil;
            _pendingUndoArticleSuppressionKey = nil;
            _pendingUndoLedgerRawWord = nil;
            _pendingUndoReplacedPrefix = nil;
            if (reverted) {
                _lastCommittedSurfaceWord = nil;
                _lastCommittedRawOutput = nil;
                return YES;
            }
        }
        _pendingUndoRawInput = nil;
        _pendingUndoCommittedOutput = nil;
        _pendingUndoCleanWord = nil;
        _pendingUndoArticleSuppressionKey = nil;
        _pendingUndoLedgerRawWord = nil;
        _pendingUndoReplacedPrefix = nil;
        _lastCommittedSurfaceWord = nil;
        _lastCommittedRawOutput = nil;
        if (hasBufferedText) {
            [self commitComposition:sender];
        }
        return NO;
    }

    if (keyCode == KEY_SPACE) {
        _pendingGrammarSuggestion = nil;
        if ([self ownsSharedCandidates]) {
            [[PlumeGrammarPillPanel sharedPill] hidePill];
        }
        if (hasBufferedText) {
            if (_sawTechnicalCharInSegment) {
                BOOL addSpace = ShouldCommitWordWithSpace();
                [self commitText:[self originalBuffer] withTrailingSpace:addSpace recordLearning:NO allowArticleCorrection:NO client:sender];
                return YES;
            }
            _inTechnicalLine = NO;
            BOOL shouldLearn = NO;
            NSString *target = nil;
            BOOL panelVisibleForSpace = [self ownsSharedCandidates] &&
                                        ([PlumeCandidatePanel sharedPanel].isPanelVisible || [sharedCandidates isVisible]);
            if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
                target = [[self composedBuffer] copy];
                shouldLearn = YES;
            } else {
                [self ensureCandidatesUpToDate];
                if (panelVisibleForSpace && _candidates.count > 0 &&
                    (!preference || [preference objectForKey:@"learnerMode"] == nil || [preference boolForKey:@"learnerMode"])) {
                    target = [_candidates.firstObject copy];
                    shouldLearn = NO;
                } else {
                    target = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
                }
            }
            BOOL addSpace = ShouldCommitWordWithSpace();
            [self commitText:target withTrailingSpace:addSpace recordLearning:shouldLearn client:sender];
            return YES;
        }
        if (_recentDirectDigits.length > 0) {
            if (!_recentWords)
                _recentWords = [[NSMutableArray alloc] init];
            [_recentWords addObject:[_recentDirectDigits copy]];
            while (_recentWords.count > MAX_RECENT_WORDS)
                [_recentWords removeObjectAtIndex:0];
            _inTechnicalLine = NO;
        }
        _recentDirectDigits = nil;
        if (_swallowNextSpaceAfterPunctuation) {
            _swallowNextSpaceAfterPunctuation = NO;
            return YES;
        }
        if (_lastCommittedRawOutput.length > 0 && ![_lastCommittedRawOutput hasSuffix:@" "]) {
            _lastCommittedRawOutput = [_lastCommittedRawOutput stringByAppendingString:@" "];
        }
        return NO;
    }

    if (keyCode == KEY_RETURN || keyCode == KEY_KEYPAD_ENTER) {
        BOOL wasSwallowSpace = _swallowNextSpaceAfterPunctuation;
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            // Standalone "?" followed by Return commits "?" and lets Return pass through to send/newline.
            if ([bufferedText isEqualToString:@"?"]) {
                [self commitText:@"?" withTrailingSpace:NO recordLearning:NO client:sender];
                [self resetContext];
                return NO;
            }
            if (_sawTechnicalCharInSegment) {
                [self commitText:[self originalBuffer] withTrailingSpace:NO recordLearning:NO allowArticleCorrection:NO client:sender];
                return YES;
            }
            _inTechnicalLine = NO;
            if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
                [self commitText:[self composedBuffer] withTrailingSpace:NO recordLearning:YES client:sender];
                return YES;
            }
            [self ensureCandidatesUpToDate];
            BOOL isReverseLookup = [bufferedText hasPrefix:@"?"] && bufferedText.length > 1;
            NSString *target = (_candidates.count > 0) ? [_candidates.firstObject copy] : [[self originalBuffer] copy];
            if (isReverseLookup) {
                [self commitText:target withTrailingSpace:NO recordLearning:NO allowArticleCorrection:NO client:sender];
            } else {
                [self commitText:target withTrailingSpace:NO recordLearning:NO client:sender];
            }
            return YES;
        }
        if (wasSwallowSpace && sender &&
            [sender respondsToSelector:@selector(selectedRange)] &&
            [sender respondsToSelector:@selector(stringFromRange:actualRange:)] &&
            [sender respondsToSelector:@selector(insertText:replacementRange:)]) {
            NSRange sel = [sender selectedRange];
            if (sel.location != NSNotFound && sel.length == 0 && sel.location >= 1) {
                NSRange prevSpaceRange = NSMakeRange(sel.location - 1, 1);
                NSRange actual = NSMakeRange(0, 0);
                NSString *prevChar = [sender stringFromRange:prevSpaceRange actualRange:&actual];
                if ([prevChar isEqualToString:@" "]) {
                    [self performClientInsertText:@"" replacementRange:prevSpaceRange client:sender];
                }
            }
        }
        _recentDirectDigits = nil;
        [self resetContext];
        return NO;
    }

    if (keyCode == KEY_ESC) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        _deadKeyState = 0;
        if (!hasBufferedText) {
            _pendingGrammarSuggestion = nil;
            [[PlumeGrammarPillPanel sharedPill] hidePill];
            [[PlumeCandidatePanel sharedPanel] hidePanel];
            if ([self ownsSharedCandidates] && [sharedCandidates isVisible]) {
                [sharedCandidates hide];
            }
            return NO;
        }
        if (_hasNavigatedCandidates) {
            _hasNavigatedCandidates = NO;
            _currentCandidateIndex = 1;
            [self setComposedBuffer:bufferedText];
            [self showPreeditString:bufferedText];
            [self refreshCandidateWindow];
            return YES;
        }
        if (sender) {
            [sender setMarkedText:@""
                   selectionRange:NSMakeRange(0, 0)
                 replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
        } else if ([self server]) {
            [self cancelComposition];
        }
        [self reset];
        return YES;
    }

    BOOL isCandidatesVisible = [self ownsSharedCandidates] &&
                               ([PlumeCandidatePanel sharedPanel].isPanelVisible || [sharedCandidates isVisible]);
    if (isCandidatesVisible && hasBufferedText) {
        if (keyCode == KEY_ARROW_DOWN) {
            [self ensureCandidatesUpToDate];
            if (!_hasNavigatedCandidates) {
                _hasNavigatedCandidates = YES;
                if (_candidates.count > 1) {
                    _currentCandidateIndex = 2;
                } else {
                    _currentCandidateIndex = 1;
                }
            } else {
                _currentCandidateIndex = MIN(_currentCandidateIndex + 1, (NSInteger)_candidates.count);
            }
            if (_candidates.count > 0 && _currentCandidateIndex >= 1 && _currentCandidateIndex <= (NSInteger)_candidates.count) {
                NSString *selCand = _candidates[_currentCandidateIndex - 1];
                [self setComposedBuffer:selCand];
                [self showPreeditString:selCand];
                [self refreshCandidateWindow];
            }
            return YES;
        }

        if (keyCode == KEY_ARROW_UP) {
            [self ensureCandidatesUpToDate];
            _hasNavigatedCandidates = YES;
            _currentCandidateIndex = MAX(_currentCandidateIndex - 1, 1);
            if (_candidates.count > 0 && _currentCandidateIndex <= (NSInteger)_candidates.count) {
                NSString *selCand = _candidates[_currentCandidateIndex - 1];
                [self setComposedBuffer:selCand];
                [self showPreeditString:selCand];
                [self refreshCandidateWindow];
            }
            return YES;
        }

        if (keyCode == KEY_PAGE_DOWN) {
            [self ensureCandidatesUpToDate];
            _hasNavigatedCandidates = YES;
            _currentCandidateIndex = MIN(_currentCandidateIndex + 9, (NSInteger)_candidates.count);
            if (_candidates.count > 0 && _currentCandidateIndex <= (NSInteger)_candidates.count) {
                NSString *selCand = _candidates[_currentCandidateIndex - 1];
                [self setComposedBuffer:selCand];
                [self showPreeditString:selCand];
                [self refreshCandidateWindow];
            }
            return YES;
        }

        if (keyCode == KEY_PAGE_UP) {
            [self ensureCandidatesUpToDate];
            _hasNavigatedCandidates = YES;
            _currentCandidateIndex = MAX(_currentCandidateIndex - 9, 1);
            if (_candidates.count > 0 && _currentCandidateIndex <= (NSInteger)_candidates.count) {
                NSString *selCand = _candidates[_currentCandidateIndex - 1];
                [self setComposedBuffer:selCand];
                [self showPreeditString:selCand];
                [self refreshCandidateWindow];
            }
            return YES;
        }
    }

    if (!hasBufferedText && (keyCode == KEY_ARROW_UP || keyCode == KEY_ARROW_DOWN ||
                             keyCode == KEY_PAGE_UP || keyCode == KEY_PAGE_DOWN)) {
        _pendingGrammarSuggestion = nil;
        [[PlumeGrammarPillPanel sharedPill] hidePill];
    }

    if (keyCode == KEY_TAB || keyCode == KEY_ARROW_LEFT || keyCode == KEY_ARROW_RIGHT ||
        keyCode == KEY_ARROW_UP || keyCode == KEY_ARROW_DOWN ||
        keyCode == KEY_PAGE_UP || keyCode == KEY_PAGE_DOWN ||
        keyCode == KEY_HOME || keyCode == KEY_END) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        BOOL isShiftPressed = (event.modifierFlags & NSEventModifierFlagShift) != 0;
        if (keyCode == KEY_TAB && !isShiftPressed && !hasBufferedText && _pendingGrammarSuggestion != nil &&
            engine.activeScene != PlumeInputSceneCode) {
            if ([self tryApplyPendingGrammarSuggestionWithClient:sender]) {
                return YES;
            }
        }
        _pendingGrammarSuggestion = nil;
        if ([self ownsSharedCandidates]) {
            [[PlumeGrammarPillPanel sharedPill] hidePill];
        }
        if (hasBufferedText) {
            [self commitComposition:sender];
        } else if (keyCode != KEY_TAB) {
            [self resetContext];
        }
        return NO;
    }

    // Physical dead-key press on AZERTY / QWERTZ / Canadian French (e.g. ^ or ¨ where characters is empty):
    if (characters.length == 0) {
        BOOL isDeadPrefix = NO;
        [self translateDeadKeyEvent:event consumedAsDeadKeyPrefix:&isDeadPrefix];
        if (isDeadPrefix)
            return YES;
        return NO;
    }

    unichar ch = [characters characterAtIndex:0];
    if (ch >= 0xF700 && ch <= 0xF8FF) {
        _pendingGrammarSuggestion = nil;
        if ([self ownsSharedCandidates]) {
            [[PlumeGrammarPillPanel sharedPill] hidePill];
        }
        if (hasBufferedText) {
            [self commitComposition:sender];
        }
        return NO;
    }
    if (IsFrenchInputLetter(ch) || ([bufferedText hasPrefix:@"?"] && IsReverseLookupQueryChar(ch))) {
        _swallowNextSpaceAfterPunctuation = NO;
        [self originalBufferAppend:characters client:sender];
        [self refreshCandidateWindow];
        return YES;
    }

    // Start provisional offline reverse-lookup mode when "?" is typed cleanly at word boundary;
    // avoid hijacking URLs/code or double question marks ("??", "Quoi??").
    if (!hasBufferedText && [characters isEqualToString:@"?"]) {
        BOOL afterTechOrPunct = (engine.activeScene == PlumeInputSceneCode ||
                                 _sawTechnicalCharInSegment ||
                                 _inTechnicalLine ||
                                 _swallowNextSpaceAfterPunctuation ||
                                 (_lastCommittedRawOutput.length > 0 && ![_lastCommittedRawOutput hasSuffix:@" "]));
        if (!afterTechOrPunct) {
            _swallowNextSpaceAfterPunctuation = NO;
            _recentDirectDigits = nil;
            [self originalBufferAppend:@"?" client:sender];
            return YES;
        }
    }

    if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch]) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (!hasBufferedText) {
            _pendingGrammarSuggestion = nil;
            if ([self ownsSharedCandidates]) {
                [[PlumeGrammarPillPanel sharedPill] hidePill];
            }
            if (!_recentDirectDigits)
                _recentDirectDigits = [[NSMutableString alloc] init];
            [_recentDirectDigits appendString:characters];
            return NO;
        }

        // Preserve time/unit expressions like "10h30" or "2d" without treating "3" as candidate #3 for "h".
        if (_recentDirectDigits.length > 0 && bufferedText.length == 1) {
            NSString *literalWithDigit = [bufferedText stringByAppendingString:characters];
            [self commitText:literalWithDigit withTrailingSpace:NO recordLearning:NO client:sender];
            _recentDirectDigits = [NSMutableString stringWithString:characters];
            return YES;
        }

        [self ensureCandidatesUpToDate];
        NSInteger pressedNumber = characters.integerValue;
        BOOL allowDigitSelect = isCandidatesVisible && _candidates.count > 0;
        if (allowDigitSelect) {
            NSInteger pageSize = 9;
            if (pressedNumber >= 1 && pressedNumber <= pageSize) {
                NSString *candidate = nil;
                NSInteger selectedCandidateIndex = MAX(_currentCandidateIndex - 1, 0);
                NSInteger pageStartIndex = (selectedCandidateIndex / pageSize) * pageSize;
                NSInteger candidateIndex = pageStartIndex + pressedNumber - 1;
                if (candidateIndex < (NSInteger)_candidates.count) {
                    candidate = _candidates[candidateIndex];
                } else if (sharedCandidates) {
                    NSInteger ident = [sharedCandidates candidateIdentifierAtLineNumber:pressedNumber - 1];
                    if (ident != NSNotFound && ident >= 0 && [sharedCandidates selectCandidateWithIdentifier:ident]) {
                        candidate = [sharedCandidates selectedCandidateString].string;
                    }
                }
                if (candidate.length > 0) {
                    NSString *cleanCand = [ConversionEngine stripCandidateAnnotation:candidate];
                    BOOL addSpace = ShouldCommitWordWithSpace();
                    [self commitText:cleanCand withTrailingSpace:addSpace recordLearning:YES client:sender];
                    return YES;
                }
            }
        }

        NSString *literalWithDigit = [bufferedText stringByAppendingString:characters];
        [self commitText:literalWithDigit withTrailingSpace:NO recordLearning:NO allowArticleCorrection:NO client:sender];
        return YES;
    }

    if (hasBufferedText && ([self isFrenchApostrophe:characters] || [characters isEqualToString:@"-"])) {
        if ([self isFrenchApostrophe:characters] &&
            (engine.activeScene == PlumeInputSceneCode || _sawTechnicalCharInSegment || _inTechnicalLine)) {
            [self commitText:bufferedText withTrailingSpace:NO recordLearning:NO allowArticleCorrection:NO client:sender];
            return NO;
        }
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        NSString *extension = [characters isEqualToString:@"-"] ? @"-" : @"’";
        [self originalBufferAppend:extension client:sender];
        [self refreshCandidateWindow];
        return YES;
    }

    if ([[NSCharacterSet punctuationCharacterSet] characterIsMember:ch] ||
        [[NSCharacterSet symbolCharacterSet] characterIsMember:ch]) {
        BOOL wasSwallowSpace = _swallowNextSpaceAfterPunctuation;
        _swallowNextSpaceAfterPunctuation = NO;
        if ([characters isEqualToString:@","]) {
            _inTechnicalLine = NO;
        }
        if (IsTechnicalLiteralPunctuation(characters)) {
            _sawTechnicalCharInSegment = YES;
            _inTechnicalLine = YES;
        }
        if (hasBufferedText) {
            [self commitFrenchPunctuation:characters client:sender];
            return YES;
        }
        _pendingGrammarSuggestion = nil;
        if ([self ownsSharedCandidates]) {
            [[PlumeGrammarPillPanel sharedPill] hidePill];
        }
        if (wasSwallowSpace && IsClosingDelimiter(characters) && sender &&
            [sender respondsToSelector:@selector(selectedRange)] &&
            [sender respondsToSelector:@selector(stringFromRange:actualRange:)]) {
            NSRange sel = [sender selectedRange];
            if (sel.location != NSNotFound && sel.location >= 1) {
                NSRange prevSpaceRange = NSMakeRange(sel.location - 1, 1);
                NSRange actual = NSMakeRange(NSNotFound, 0);
                NSString *prevChar = [sender stringFromRange:prevSpaceRange actualRange:&actual];
                if ([prevChar isEqualToString:@" "]) {
                    NSRange resolved = (actual.location != NSNotFound && actual.length > 0) ? actual : prevSpaceRange;
                    [self performClientInsertText:characters replacementRange:resolved client:sender];
                    _recentDirectDigits = nil;
                    _lastCommittedRawOutput = nil;
                    if ([characters isEqualToString:@"."] || [characters isEqualToString:@"!"] || [characters isEqualToString:@"?"]) {
                        [self resetContext];
                    }
                    return YES;
                }
            }
        }
        if ([characters isEqualToString:@";"] && (_sawTechnicalCharInSegment || _inTechnicalLine)) {
            _sawTechnicalCharInSegment = NO;
            _recentDirectDigits = nil;
            return NO;
        }
        _recentDirectDigits = nil;
    }

    _recentDirectDigits = nil;
    _swallowNextSpaceAfterPunctuation = NO;
    return NO;
}

- (BOOL)isFrenchApostrophe:(NSString *)characters {
    return [characters isEqualToString:@"'"] || [characters isEqualToString:@"‘"] || [characters isEqualToString:@"’"];
}

- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender {
    NSString *original = [[self originalBuffer] copy];
    BOOL isTechnicalPunct = [punctuation isEqualToString:@";"] ||
                            [punctuation isEqualToString:@":"] ||
                            [punctuation isEqualToString:@"?"] ||
                            [punctuation isEqualToString:@"!"] ||
                            [punctuation isEqualToString:@"."];
    BOOL isTechnical = IsTechnicalLiteralPunctuation(punctuation) ||
                       HasMixedInternalCamelCase(original) ||
                       ([punctuation isEqualToString:@":"] && IsURISchemeOrHostPrefix(original)) ||
                       (isTechnicalPunct && (_sawTechnicalCharInSegment || _inTechnicalLine));

    BOOL shouldLearn = NO;
    NSString *text = nil;
    if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
        text = [[self composedBuffer] copy];
        shouldLearn = YES;
    } else if (isTechnical) {
        text = original;
    } else {
        text = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
    }
    if (text.length == 0)
        text = original;

    NSString *cleanText = [[ConversionEngine stripCandidateAnnotation:text] copy];
    if (cleanText.length == 0)
        cleanText = original;

    if (shouldLearn && original.length > 0 && _recentDirectDigits.length == 0 && ![original hasPrefix:@"?"]) {
        [engine recordWordSelection:cleanText forInput:original];
    }

    NSSet *spacedPunctuation = [NSSet setWithArray:@[ @";", @":", @"!", @"?" ]];
    NSSet *sentenceEndings = [NSSet setWithArray:@[ @".", @"!", @"?" ]];
    BOOL insertedTrailingSpace = NO;
    BOOL preserveAbbreviationContext = [punctuation isEqualToString:@"."] && IsNonSentenceEndingAbbreviation(cleanText);

    NSString *punctSuffix = punctuation;
    BOOL useFrenchSpacing = !isTechnical &&
                            [spacedPunctuation containsObject:punctuation] &&
                            ![original isEqualToString:@"?"] &&
                            (_hasNavigatedCandidates || [engine shouldUseFrenchTypographicSpacingForWord:cleanText context:[self recentContext]]);
    if ([punctuation isEqualToString:@","] && [cleanText hasSuffix:@","]) {
        punctSuffix = @" ";
        insertedTrailingSpace = YES;
    } else if ([punctuation isEqualToString:@"."] && [cleanText hasSuffix:@"."] && ![cleanText isEqualToString:@"."]) {
        punctSuffix = @"";
        insertedTrailingSpace = NO;
    } else if (useFrenchSpacing) {
        punctSuffix = [NSString stringWithFormat:@"\u202F%@ ", punctuation];
        insertedTrailingSpace = YES;
    } else if ([punctuation isEqualToString:@","]) {
        punctSuffix = [NSString stringWithFormat:@"%@ ", punctuation];
        insertedTrailingSpace = YES;
    }

    BOOL hadDirectDigits = (_recentDirectDigits.length > 0);
    _recentDirectDigits = nil;
    if (IsTechnicalLiteralPunctuation(punctuation) ||
        ([punctuation isEqualToString:@"."] && _inTechnicalLine)) {
        _sawTechnicalCharInSegment = YES;
        _inTechnicalLine = YES;
    } else {
        _sawTechnicalCharInSegment = NO;
        if ([punctuation isEqualToString:@","]) {
            _inTechnicalLine = NO;
        }
    }
    id targetClient = sender ?: _currentClient ?: [self client];
    if (!isTechnical && ![original hasPrefix:@"?"] &&
        [self tryApplyPrecedingArticleCorrectionForWord:cleanText
                                          originalInput:original
                                         trailingSuffix:punctSuffix
                                                 client:targetClient]) {
        _pendingGrammarSuggestion = nil;
        [self reset];
        _swallowNextSpaceAfterPunctuation = insertedTrailingSpace;
        if ([sentenceEndings containsObject:punctuation] && !preserveAbbreviationContext)
            [self resetContext];
        return;
    }

    [self recordCommittedWord:cleanText];
    NSString *finalOut = [cleanText stringByAppendingString:punctSuffix];
    [self setOriginalBuffer:@""];
    [self setComposedBuffer:@""];
    _candidates = [[NSMutableArray alloc] init];
    if ([self ownsSharedCandidates]) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
    }
    [self performClientInsertText:finalOut replacementRange:NSMakeRange(NSNotFound, NSNotFound) client:targetClient];
    _lastCommittedSurfaceWord = [cleanText copy];
    _lastCommittedRawOutput = [finalOut copy];
    if (_deactivatedDuringCommit) {
        _deactivatedDuringCommit = NO;
        return;
    }
    if (original.length > 0 && !hadDirectDigits && ![original hasPrefix:@"?"] && ![cleanText isEqualToString:original]) {
        _pendingUndoRawInput = [original copy];
        _pendingUndoCommittedOutput = [finalOut copy];
        _pendingUndoCleanWord = [cleanText copy];
        _pendingUndoArticleSuppressionKey = nil;
        _pendingUndoLedgerRawWord = [original copy];
        _pendingUndoReplacedPrefix = nil;
        [engine recordCorrectionEventForRawInput:original
                                   correctedWord:cleanText
                                       errorType:([[engine normalizeFrenchText:cleanText] isEqualToString:[engine normalizeFrenchText:original]]
                                                     ? @"accent_or_elision"
                                                     : @"phonetic_or_spelling")];
    } else {
        _pendingUndoRawInput = nil;
        _pendingUndoCommittedOutput = nil;
        _pendingUndoCleanWord = nil;
    }
    _pendingGrammarSuggestion = (!isTechnical && !_suppressGrammarPillForCommit && engine.activeScene != PlumeInputSceneCode)
        ? [engine grammarSuggestionForSentenceTokens:_recentWords]
        : nil;
    [self reset];
    _swallowNextSpaceAfterPunctuation = insertedTrailingSpace;
    if (!isTechnical && [sentenceEndings containsObject:punctuation] && !preserveAbbreviationContext) {
        [self resetContext];
    } else if (_pendingGrammarSuggestion != nil) {
        [self refreshCandidateWindow];
    }
}

- (BOOL)deleteBackward:(id)sender {
    NSMutableString *originalText = [self originalBuffer];

    if (originalText.length > 0) {
        NSRange lastCharRange = [originalText rangeOfComposedCharacterSequenceAtIndex:originalText.length - 1];
        NSString *convertedString = [originalText substringToIndex:lastCharRange.location];
        _insertionIndex = convertedString.length;

        [self setComposedBuffer:convertedString];
        [self setOriginalBuffer:convertedString];
        _candidatesSnapshotInput = nil;
        _hasNavigatedCandidates = NO;
        _currentCandidateIndex = 1;

        [self showPreeditString:convertedString];

        if (convertedString && convertedString.length > 0) {
            [self refreshCandidateWindow];
        } else {
            [self reset];
        }
        return YES;
    }
    return NO;
}

- (void)commitComposition:(id)sender {
    if ([self originalBuffer].length == 0 && [self composedBuffer].length == 0)
        return;
    BOOL shouldLearn = NO;
    NSString *target = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
    _suppressGrammarPillForCommit = YES;
    @try {
        [self commitText:target withTrailingSpace:NO recordLearning:shouldLearn client:(sender ?: _currentClient)];
    } @finally {
        _suppressGrammarPillForCommit = NO;
    }
    [self resetContext];
}

- (void)commitCompositionWithoutSpace:(id)sender {
    BOOL shouldLearn = NO;
    NSString *target = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
    [self commitText:target withTrailingSpace:NO recordLearning:shouldLearn client:sender];
}

- (void)reset {
    [self setComposedBuffer:@""];
    [self setOriginalBuffer:@""];
    _insertionIndex = 0;
    _currentCandidateIndex = 1;
    _deadKeyState = 0;
    _hasNavigatedCandidates = NO;
    _autoCommitDefault = NO;
    _candidatesSnapshotInput = nil;
    _swallowNextSpaceAfterPunctuation = NO;
    _candidates = [[NSMutableArray alloc] init];
    if ([self ownsSharedCandidates]) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
        [[PlumeGrammarPillPanel sharedPill] hidePill];
        if ([sharedCandidates isVisible]) {
            [sharedCandidates clearSelection];
            [sharedCandidates hide];
        }
    }
}

- (void)resetContext {
    [_recentWords removeAllObjects];
    _recentDirectDigits = nil;
    _lastCommittedSurfaceWord = nil;
    _lastCommittedRawOutput = nil;
    _pendingUndoRawInput = nil;
    _pendingUndoCommittedOutput = nil;
    _pendingUndoCleanWord = nil;
    _pendingUndoArticleSuppressionKey = nil;
    _pendingUndoLedgerRawWord = nil;
    _pendingUndoReplacedPrefix = nil;
    _pendingGrammarSuggestion = nil;
    if ([self ownsSharedCandidates]) {
        [[PlumeGrammarPillPanel sharedPill] hidePill];
    }
    _sawTechnicalCharInSegment = NO;
    _inTechnicalLine = NO;
}

- (NSDictionary<NSString *, NSString *> *)pendingGrammarSuggestion {
    return _pendingGrammarSuggestion;
}

- (NSString *)recentContext {
    if (_recentWords.count == 0)
        return nil;
    return [_recentWords componentsJoinedByString:@" "];
}

- (void)recordCommittedWord:(NSString *)word {
    if (!word || word.length == 0)
        return;
    if (!_recentWords)
        _recentWords = [[NSMutableArray alloc] init];
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *normalized = [[trimmed lowercaseString] stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    NSSet *elidedPrefixes = [NSSet setWithArray:@[
        @"c'", @"d'", @"j'", @"l'", @"m'", @"n'", @"qu'", @"s'", @"t'",
        @"jusqu'", @"lorsqu'", @"puisqu'", @"presqu'", @"quoiqu'"
    ]];
    if ([elidedPrefixes containsObject:normalized]) {
        [_recentWords addObject:normalized];
        while (_recentWords.count > MAX_RECENT_WORDS)
            [_recentWords removeObjectAtIndex:0];
        return;
    }

    trimmed = [trimmed stringByTrimmingCharactersInSet:[NSCharacterSet punctuationCharacterSet]];
    if (trimmed.length == 0)
        return;

    if ([trimmed containsString:@" "]) {
        for (NSString *part in [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
            if (part.length > 0)
                [self recordCommittedWord:part];
        }
        return;
    }

    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    for (NSInteger i = 0; i < (NSInteger)trimmed.length; i++) {
        unichar character = [trimmed characterAtIndex:i];
        if (![letters characterIsMember:character] && character != '\'' && character != 0x2019 && character != '-')
            return;
    }

    normalized = [[trimmed lowercaseString] stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    if ([_recentWords.lastObject hasSuffix:@"'"])
        _recentWords[_recentWords.count - 1] = [_recentWords.lastObject stringByAppendingString:normalized];
    else
        [_recentWords addObject:normalized];
    while (_recentWords.count > MAX_RECENT_WORDS) {
        [_recentWords removeObjectAtIndex:0];
    }
}

- (NSMutableString *)composedBuffer {
    if (_composedBuffer == nil) {
        _composedBuffer = [[NSMutableString alloc] init];
    }
    return _composedBuffer;
}

- (void)setComposedBuffer:(NSString *)string {
    NSMutableString *buffer = [self composedBuffer];
    [buffer setString:string ?: @""];
}

- (NSMutableString *)originalBuffer {
    if (_originalBuffer == nil) {
        _originalBuffer = [[NSMutableString alloc] init];
    }
    return _originalBuffer;
}

- (void)setOriginalBuffer:(NSString *)input {
    NSMutableString *buffer = [self originalBuffer];
    [buffer setString:input ?: @""];
    _candidatesSnapshotInput = nil;
}

- (void)showPreeditString:(NSString *)input {
    NSString *safeInput = input ?: @"";
    NSDictionary *attrs = [self markForStyle:kTSMHiliteSelectedRawText atRange:NSMakeRange(0, safeInput.length)];
    NSAttributedString *attrString = [[NSAttributedString alloc] initWithString:safeInput attributes:attrs];

    id targetClient = _currentClient ?: [self client];
    [targetClient setMarkedText:attrString
                 selectionRange:NSMakeRange(safeInput.length, 0)
               replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
}

- (void)originalBufferAppend:(NSString *)input client:(id)sender {
    if (sender)
        _currentClient = sender;
    NSMutableString *buffer = [self originalBuffer];
    [buffer appendString:input];
    _candidatesSnapshotInput = nil;
    _insertionIndex = buffer.length;
    [self showPreeditString:buffer];
}

- (void)appendToComposedBuffer:(NSString *)input {
    NSMutableString *buffer = [self composedBuffer];
    [buffer appendString:input];
}

- (NSArray *)candidates:(id)sender {
    [self ensureCandidatesUpToDate];
    if ([self originalBuffer].length == 0 && _pendingGrammarSuggestion != nil && sender != nil) {
        NSString *hint = [NSString stringWithFormat:@"Tab ⇥ %@%@%@",
                          _pendingGrammarSuggestion[@"suggestion"] ?: @"",
                          PlumeCandidateAnnotationSeparator,
                          _pendingGrammarSuggestion[@"reason"] ?: @""];
        return @[ hint ];
    }
    if (sender != nil) {
        return [engine annotatedDisplayCandidatesForCandidates:_candidates
                                                 originalInput:[self originalBuffer]
                                                       context:[self recentContext]];
    }
    return [_candidates copy];
}

- (void)candidateSelectionChanged:(NSAttributedString *)candidateString {
    NSString *cleanCandidate = [ConversionEngine stripCandidateAnnotation:candidateString.string];
    [self setComposedBuffer:cleanCandidate];

    NSUInteger selectedIndex = [_candidates indexOfObject:cleanCandidate];
    if (selectedIndex != NSNotFound)
        _currentCandidateIndex = (NSInteger)selectedIndex + 1;

    if (_hasNavigatedCandidates)
        [self showPreeditString:cleanCandidate];

    _insertionIndex = [self originalBuffer].length;
}

- (BOOL)tryApplyPendingGrammarSuggestionWithClient:(id)sender {
    if (!_pendingGrammarSuggestion)
        return NO;
    NSString *wrong = _pendingGrammarSuggestion[@"wrong"];
    NSString *suggestion = _pendingGrammarSuggestion[@"suggestion"];
    _pendingGrammarSuggestion = nil;
    [[PlumeGrammarPillPanel sharedPill] hidePill];
    id targetClient = sender ?: _currentClient ?: [self client];
    if (wrong.length > 0 && suggestion.length > 0 &&
        [targetClient respondsToSelector:@selector(selectedRange)] &&
        [targetClient respondsToSelector:@selector(stringFromRange:actualRange:)] &&
        [targetClient respondsToSelector:@selector(insertText:replacementRange:)]) {
        NSRange sel = [targetClient selectedRange];
        if (sel.location != NSNotFound && sel.length == 0) {
            NSArray<NSString *> *suffixes = @[ @" ", @", ", @"\u202F; ", @"\u202F: ", @"; ", @": ", @"" ];
            for (NSString *suffix in suffixes) {
                NSString *candidateWrong = [wrong stringByAppendingString:suffix];
                NSUInteger len = candidateWrong.length;
                if (sel.location >= len) {
                    NSRange replaceRange = NSMakeRange(sel.location - len, len);
                    NSRange actual = NSMakeRange(NSNotFound, 0);
                    NSString *preceding = [targetClient stringFromRange:replaceRange actualRange:&actual];
                    if ([preceding isEqualToString:candidateWrong]) {
                        NSRange resolvedRange = (actual.location != NSNotFound && actual.length > 0) ? actual : replaceRange;
                        NSString *applied = [suggestion stringByAppendingString:suffix];
                        [self performClientInsertText:applied replacementRange:resolvedRange client:targetClient];
                        NSUInteger tokensToPop = [wrong containsString:@" "] ? 2 : 1;
                        while (tokensToPop > 0 && _recentWords.count > 0) {
                            [_recentWords removeLastObject];
                            tokensToPop--;
                        }
                        [self recordCommittedWord:suggestion];
                        _lastCommittedSurfaceWord = [suggestion copy];
                        _lastCommittedRawOutput = [applied copy];
                        _pendingUndoRawInput = nil;
                        _pendingUndoCommittedOutput = nil;
                        _pendingUndoCleanWord = nil;
                        return YES;
                    }
                }
            }
        }
    }
    return NO;
}

- (void)candidateSelected:(NSAttributedString *)candidateString {
    if ([candidateString.string hasPrefix:@"Tab ⇥ "] && _pendingGrammarSuggestion != nil) {
        if ([self tryApplyPendingGrammarSuggestionWithClient:_currentClient]) {
            [self reset];
            return;
        }
    }
    NSString *cleanCandidate = [ConversionEngine stripCandidateAnnotation:candidateString.string];
    [self setComposedBuffer:cleanCandidate];
    BOOL addSpace = ShouldCommitWordWithSpace();
    [self commitText:cleanCandidate withTrailingSpace:addSpace recordLearning:YES client:_currentClient];
}

- (void)_updateComposedBuffer:(NSAttributedString *)candidateString {
    [self setComposedBuffer:[ConversionEngine stripCandidateAnnotation:candidateString.string]];
}

- (void)applyKeyboardLayoutForClient:(id)sender {
    if (!sender || ![sender respondsToSelector:@selector(overrideKeyboardWithKeyboardNamed:)])
        return;
    NSString *layoutPref = [preference stringForKey:@"keyboardLayout"] ?: @"system";
    NSString *layoutIdentifier = KeyboardLayoutIdentifierMap()[layoutPref];
    if (layoutIdentifier.length > 0) {
        if (!_didOverrideKeyboardLayout) {
            TISInputSourceRef asciiLayout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
            if (asciiLayout) {
                NSString *asciiID = (__bridge NSString *)TISGetInputSourceProperty(asciiLayout, kTISPropertyInputSourceID);
                if (asciiID.length > 0) {
                    _preOverrideKeyboardLayoutID = [asciiID copy];
                }
                CFRelease(asciiLayout);
            }
        }
        _didOverrideKeyboardLayout = YES;
        [sender overrideKeyboardWithKeyboardNamed:layoutIdentifier];
    } else if (_didOverrideKeyboardLayout) {
        // Avoid passing nil to overrideKeyboardWithKeyboardNamed:, which triggers
        // xpc_connection_cancel() on macOS 27 IMK XPC client proxies.
        _didOverrideKeyboardLayout = NO;
        NSString *restoreID = _preOverrideKeyboardLayoutID;
        _preOverrideKeyboardLayoutID = nil;
        if (restoreID.length == 0) {
            TISInputSourceRef sysLayout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
            if (sysLayout) {
                restoreID = [(__bridge NSString *)TISGetInputSourceProperty(sysLayout, kTISPropertyInputSourceID) copy];
                CFRelease(sysLayout);
            }
        }
        if (restoreID.length > 0) {
            [sender overrideKeyboardWithKeyboardNamed:restoreID];
        }
    }
}

- (void)activateServer:(id)sender {
    [[PlumeCandidatePanel sharedPanel] hidePanel];
    [[PlumeGrammarPillPanel sharedPill] hidePill];
    _deactivatedDuringCommit = NO;
    _currentClient = sender;
    sActiveController = self;
    if ([sender respondsToSelector:@selector(bundleIdentifier)]) {
        engine.activeScene = [ConversionEngine sceneForBundleIdentifier:[sender bundleIdentifier]];
    }
    [self applyKeyboardLayoutForClient:sender];

    [self reset];
    _inTechnicalLine = NO;
    _sawTechnicalCharInSegment = NO;
    if (!_recentWords)
        _recentWords = [[NSMutableArray alloc] init];

    if (!IsInitialSetupCompleted()) {
        [InputController openInitialSetupIfNeeded];
        if (![preference boolForKey:@"hasShownOnboarding"]) {
            [preference setBool:YES forKey:@"hasShownOnboarding"];
            [self showOnboardingBanner];
        }
        return;
    }

    if (![preference boolForKey:@"hasShownOnboarding"]) {
        [preference setBool:YES forKey:@"hasShownOnboarding"];
        [self showOnboardingBanner];
    }
}

- (void)hidePalettes {
    [super hidePalettes];
    if ([self ownsSharedCandidates]) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
        [[PlumeGrammarPillPanel sharedPill] hidePill];
    }
}

- (void)inputControllerWillClose {
    if ([self ownsSharedCandidates]) {
        [[PlumeCandidatePanel sharedPanel] hidePanel];
        [[PlumeGrammarPillPanel sharedPill] hidePill];
    }
    if (sActiveController == self) {
        sActiveController = nil;
    }
}

- (void)deactivateServer:(id)sender {
    if (_isCommittingText) {
        return;
    }
    if ([self originalBuffer].length > 0) {
        [self commitComposition:(sender ?: _currentClient)];
    }
    [self reset];
    [self resetContext];
    if (sActiveController == self) {
        sActiveController = nil;
    }
}

static InputApplicationDelegate *PlumeMenuDelegate(void);

- (NSMenu *)menu {
    return [PlumeMenuDelegate() menu];
}

static NSPanel *sOnboardingPanel = nil;
static BOOL sDidAutoOpenInitialSetup = NO;

+ (void)openPreferencesURL {
    NSUInteger port = [WebServer sharedServer].port ?: 62718;
    NSString *suffix = IsInitialSetupCompleted() ? @"" : @"?setup=1";
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://localhost:%lu/index.html%@", (unsigned long)port, suffix]];
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration new];
    configuration.promptsUserIfNeeded = YES;
    configuration.createsNewApplicationInstance = NO;
    [[NSWorkspace sharedWorkspace] openURL:url configuration:configuration completionHandler:^(NSRunningApplication *_Nullable app, NSError *_Nullable error) {
        if (error) {
            NSLog(@"Failed to open preferences URL: %@", error.localizedDescription);
        }
    }];
}

+ (void)openInitialSetupIfNeeded {
    if (NSClassFromString(@"XCTestCase") != nil)
        return;
    if (IsInitialSetupCompleted() || sDidAutoOpenInitialSetup)
        return;
    sDidAutoOpenInitialSetup = YES;
    [self openPreferencesURL];
}

+ (void)dismissOnboardingTips {
    [sOnboardingPanel orderOut:nil];
    sOnboardingPanel = nil;
}

+ (void)openPreferencesFromTips:(id)sender {
    [self dismissOnboardingTips];
    [self openPreferencesURL];
}

+ (void)showOnboardingTips {
    if (NSClassFromString(@"XCTestCase") != nil)
        return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self dismissOnboardingTips];
        NSPoint mouse = [NSEvent mouseLocation];
        NSScreen *screen = nil;
        for (NSScreen *s in NSScreen.screens) {
            if (NSPointInRect(mouse, s.frame)) {
                screen = s;
                break;
            }
        }
        if (!screen)
            screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
        if (!screen)
            return;
        NSRect visible = screen.visibleFrame;
        CGFloat width = 410;
        CGFloat height = 114;
        NSRect frame = NSMakeRect(NSMaxX(visible) - width - 18, NSMaxY(visible) - height - 18, width, height);

        NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                                    styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        panel.level = NSPopUpMenuWindowLevel;
        panel.worksWhenModal = YES;
        panel.opaque = NO;
        panel.backgroundColor = [NSColor clearColor];
        panel.hasShadow = YES;
        panel.hidesOnDeactivate = NO;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                   NSWindowCollectionBehaviorFullScreenAuxiliary |
                                   NSWindowCollectionBehaviorTransient |
                                   NSWindowCollectionBehaviorIgnoresCycle;

        NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
        bg.material = NSVisualEffectMaterialPopover;
        bg.state = NSVisualEffectStateActive;
        bg.wantsLayer = YES;
        bg.layer.cornerRadius = 12;
        if (@available(macOS 10.15, *)) {
            bg.layer.cornerCurve = kCACornerCurveContinuous;
        }
        bg.layer.masksToBounds = YES;

        BOOL needsSetup = !IsInitialSetupCompleted();
        NSTextField *title = [NSTextField labelWithString:(needsSetup
                                                              ? @"Plume Française — Configuration requise"
                                                              : @"Plume Française — Astuces / Quick Tips")];
        title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        title.frame = NSMakeRect(14, 84, width - 50, 18);

        NSTextField *body = [NSTextField wrappingLabelWithString:(needsSetup
                                                                      ? @"La conversion reste en veille jusqu’à la fin de la configuration (genre, clavier, profil).\nCliquez ci-dessous pour configurer et activer."
                                                                      : @"Espace/Space : #1  •  Entrée/Return : #1 (sans espace)  •  1–9 : choisir\n↑↓ / ◀▶ : pages  •  Tab : grammaire  •  ⌫ : annuler  •  ?mot")];
        body.font = [NSFont systemFontOfSize:11.5];
        body.textColor = [NSColor secondaryLabelColor];
        body.frame = NSMakeRect(14, 38, width - 28, 40);

        NSButton *prefsBtn = [NSButton buttonWithTitle:(needsSetup ? @"Configurer / Open Setup" : @"Préférences / Preferences")
                                                target:self
                                                action:@selector(openPreferencesFromTips:)];
        prefsBtn.bezelStyle = NSBezelStyleRounded;
        prefsBtn.controlSize = NSControlSizeSmall;
        prefsBtn.frame = NSMakeRect(12, 8, 178, 22);

        NSButton *closeBtn = [NSButton buttonWithTitle:@"×" target:self action:@selector(dismissOnboardingTips)];
        closeBtn.bordered = NO;
        closeBtn.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
        closeBtn.frame = NSMakeRect(width - 30, 82, 22, 22);

        [bg addSubview:title];
        [bg addSubview:body];
        [bg addSubview:prefsBtn];
        [bg addSubview:closeBtn];
        if (NSApp && NSApp.isHidden) {
            [NSApp unhideWithoutActivation];
        }
        panel.contentView = bg;
        [panel displayIfNeeded];
        [panel orderFrontRegardless];
        sOnboardingPanel = panel;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (sOnboardingPanel == panel) {
                [self dismissOnboardingTips];
            }
        });
    });
}

- (void)dismissOnboardingBanner {
    [InputController dismissOnboardingTips];
}

- (void)openPreferencesFromBanner:(id)sender {
    [InputController openPreferencesFromTips:sender];
}

- (void)showOnboardingBanner {
    [InputController showOnboardingTips];
}

static InputApplicationDelegate *PlumeMenuDelegate(void) {
    id del = NSApp.delegate;
    if ([del isKindOfClass:[InputApplicationDelegate class]]) {
        return (InputApplicationDelegate *)del;
    }
    static InputApplicationDelegate *sSharedMenuDelegate = nil;
    if (!sSharedMenuDelegate) {
        sSharedMenuDelegate = [[InputApplicationDelegate alloc] init];
        [sSharedMenuDelegate ensureMenuConfigured];
    }
    return sSharedMenuDelegate;
}

- (void)showIMEPreferences:(id)sender {
    [InputController openPreferencesURL];
}

- (void)toggleCommitWordWithSpace:(id)sender {
    [PlumeMenuDelegate() toggleCommitWordWithSpace:sender];
}

- (void)toggleLearnerMode:(id)sender {
    [PlumeMenuDelegate() toggleLearnerMode:sender];
}

- (void)toggleAssistivePaused:(id)sender {
    [PlumeMenuDelegate() toggleAssistivePaused:sender];
}

- (void)showTipsCard:(id)sender {
    [PlumeMenuDelegate() showTipsCard:sender];
}

- (void)selectGenderAgreement:(id)sender {
    [PlumeMenuDelegate() selectGenderAgreement:sender];
}

- (void)selectKeyboardLayout:(id)sender {
    [PlumeMenuDelegate() selectKeyboardLayout:sender];
}

- (void)clickAbout:(NSMenuItem *)sender {
    [self openUrl:@"https://github.com/JinyanShao/Plume-Francaise"];
}

- (void)openUrl:(NSString *)url {
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];

    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration new];
    configuration.promptsUserIfNeeded = YES;
    configuration.createsNewApplicationInstance = NO;

    [ws openURL:[NSURL URLWithString:url]
            configuration:configuration
        completionHandler:^(NSRunningApplication *_Nullable app, NSError *_Nullable error) {
            if (error) {
                NSLog(@"Failed to run the app: %@", error.localizedDescription);
            }
        }];
}

@end
