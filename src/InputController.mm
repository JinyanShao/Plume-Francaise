#import <AppKit/NSSpellChecker.h>
#import <Carbon/Carbon.h>
#import <CoreServices/CoreServices.h>

#import "InputApplicationDelegate.h"
#import "InputController.h"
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
        technical = [NSSet setWithArray:@[ @"@", @"/", @"\\", @"_", @"~", @"+", @"=", @"*", @"<", @">", @"|", @"^" ]];
    });
    return [technical containsObject:punctuation];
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
- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender;
- (BOOL)isFrenchApostrophe:(NSString *)characters;

@end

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

    NSString *layoutPref = [preference stringForKey:@"keyboardLayout"] ?: @"us";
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
    return NSEventMaskKeyDown | NSEventMaskFlagsChanged;
}

- (BOOL)handleEvent:(NSEvent *)event client:(id)sender {
    NSUInteger modifiers = event.modifierFlags;
    BOOL handled = NO;
    switch (event.type) {
    case NSEventTypeFlagsChanged:
        if (_lastEventType == NSEventTypeFlagsChanged && _lastModifiers == modifiers) {
            return YES;
        }
        break;
    case NSEventTypeKeyDown: {
        BOOL hasBufferedText = [self originalBuffer].length > 0;
        if (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
            _deadKeyState = 0;
            _recentDirectDigits = nil;
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            _swallowNextSpaceAfterPunctuation = NO;
            return NO;
        }

        // Handle Option dead-key prefixes (e.g. Option+i for ^, Option+e for ´, Option+u for ¨)
        // and actively pending dead-key states without breaking composition.
        if (_deadKeyState != 0 || ((modifiers & NSEventModifierFlagOption) && event.characters.length == 0)) {
            if (event.keyCode == KEY_DELETE || event.keyCode == KEY_ESC) {
                _deadKeyState = 0;
                return YES;
            }
            BOOL isDeadPrefix = NO;
            NSString *composed = [self translateDeadKeyEvent:event consumedAsDeadKeyPrefix:&isDeadPrefix];
            if (isDeadPrefix) {
                return YES;
            }
            if (composed.length == 1 && IsFrenchInputLetter([composed characterAtIndex:0])) {
                _currentClient = sender;
                _swallowNextSpaceAfterPunctuation = NO;
                [self originalBufferAppend:composed client:sender];
                [self refreshCandidateWindow];
                return YES;
            }
        }

        if (modifiers & NSEventModifierFlagOption) {
            NSString *chars = event.characters;
            if (chars.length == 1 && IsFrenchInputLetter([chars characterAtIndex:0])) {
                handled = [self onKeyEvent:event client:sender];
                break;
            }
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            _recentDirectDigits = nil;
            _swallowNextSpaceAfterPunctuation = NO;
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
    if (_candidates.count == 0 ||
        (_candidates.count == 1 && !_autoCommitDefault && [_candidates.firstObject isEqualToString:originalInput])) {
        if ([sharedCandidates isVisible]) {
            [sharedCandidates hide];
        }
        return;
    }
    [sharedCandidates updateCandidates];
    [sharedCandidates show:kIMKLocateCandidatesBelowHint];
    if (!_autoCommitDefault && !_hasNavigatedCandidates) {
        [sharedCandidates clearSelection];
    }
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
    }
}

- (NSString *)resolvedTextForAutoCommitWithLearning:(BOOL *)shouldLearn {
    NSString *original = [self originalBuffer];
    if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
        if (shouldLearn)
            *shouldLearn = YES;
        return [self composedBuffer];
    }
    [self ensureCandidatesUpToDate];
    if (shouldLearn)
        *shouldLearn = NO;
    if (_autoCommitDefault && _candidates.count > 0) {
        return _candidates.firstObject;
    }
    return original;
}

- (BOOL)tryApplyPrecedingArticleCorrectionForWord:(NSString *)cleanWord
                                    originalInput:(NSString *)original
                                   trailingSuffix:(NSString *)trailingSuffix
                                           client:(id)targetClient {
    if (_lastCommittedSurfaceWord.length == 0 || _lastCommittedRawOutput.length == 0 ||
        ![_lastCommittedRawOutput hasSuffix:@" "] || !targetClient ||
        ![targetClient respondsToSelector:@selector(selectedRange)]) {
        return NO;
    }

    NSDictionary *correction = [engine articleCorrectionForInput:original
                                                         context:[self recentContext]
                                                   precedingWord:_lastCommittedSurfaceWord
                                                  resolvedTarget:cleanWord];
    if (!correction)
        return NO;

    // Clear active preedit first so selectedRange sits right after _lastCommittedRawOutput.
    if ([targetClient respondsToSelector:@selector(setMarkedText:selectionRange:replacementRange:)]) {
        [targetClient setMarkedText:@""
                     selectionRange:NSMakeRange(0, 0)
                   replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    }

    NSRange sel = [targetClient selectedRange];
    NSUInteger prevLen = _lastCommittedRawOutput.length;
    if (sel.location == NSNotFound || sel.location < prevLen)
        return NO;

    NSRange replaceRange = NSMakeRange(sel.location - prevLen, prevLen);
    if ([targetClient respondsToSelector:@selector(stringFromRange:actualRange:)]) {
        NSRange actual = NSMakeRange(0, 0);
        NSString *precedingText = [targetClient stringFromRange:replaceRange actualRange:&actual];
        if (precedingText && ![precedingText isEqualToString:_lastCommittedRawOutput]) {
            return NO;
        }
    }

    NSString *combinedPhrase = correction[@"combinedPhrase"];
    NSString *fullReplacement = [combinedPhrase stringByAppendingString:(trailingSuffix ?: @"")];

    if (_recentWords.count > 0 && correction[@"correctedDeterminer"]) {
        _recentWords[_recentWords.count - 1] = correction[@"correctedDeterminer"];
    }
    [self recordCommittedWord:cleanWord];

    [targetClient insertText:fullReplacement replacementRange:replaceRange];
    _lastCommittedSurfaceWord = [cleanWord copy];
    _lastCommittedRawOutput = [fullReplacement copy];
    return YES;
}

- (void)commitText:(NSString *)text
    withTrailingSpace:(BOOL)addSpace
       recordLearning:(BOOL)recordLearning
               client:(id)sender {
    NSString *original = [self originalBuffer];
    NSString *cleanText = [ConversionEngine stripCandidateAnnotation:text];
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
    if (_recentDirectDigits.length == 0 && !isReverseLookup &&
        [self tryApplyPrecedingArticleCorrectionForWord:cleanText
                                          originalInput:original
                                         trailingSuffix:trailingSpace
                                                 client:targetClient]) {
        _recentDirectDigits = nil;
        _deadKeyState = 0;
        _swallowNextSpaceAfterPunctuation = NO;
        [self reset];
        return;
    }

    if (_recentDirectDigits.length > 0) {
        [self recordCommittedWord:[_recentDirectDigits stringByAppendingString:cleanText]];
    } else if (![cleanText isEqualToString:@"?"]) {
        [self recordCommittedWord:cleanText];
    }

    NSString *output = [cleanText stringByAppendingString:trailingSpace];
    _recentDirectDigits = nil;
    _deadKeyState = 0;
    _swallowNextSpaceAfterPunctuation = NO;
    [targetClient insertText:output replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    _lastCommittedSurfaceWord = [cleanText copy];
    _lastCommittedRawOutput = [output copy];
    [self reset];
}

- (BOOL)onKeyEvent:(NSEvent *)event client:(id)sender {
    _currentClient = sender;
    sActiveController = self;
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
        _lastCommittedSurfaceWord = nil;
        _lastCommittedRawOutput = nil;
        if (hasBufferedText) {
            [self commitComposition:sender];
        }
        return NO;
    }

    if (keyCode == KEY_SPACE) {
        if (hasBufferedText) {
            BOOL shouldLearn = NO;
            NSString *target = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
            BOOL addSpace = [preference boolForKey:@"commitWordWithSpace"];
            [self commitText:target withTrailingSpace:addSpace recordLearning:shouldLearn client:sender];
            return YES;
        }
        _recentDirectDigits = nil;
        if (_swallowNextSpaceAfterPunctuation) {
            _swallowNextSpaceAfterPunctuation = NO;
            return YES;
        }
        return NO;
    }

    if (keyCode == KEY_RETURN || keyCode == KEY_KEYPAD_ENTER) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            // Standalone "?" followed by Return commits "?" and lets Return pass through to send/newline.
            if ([bufferedText isEqualToString:@"?"]) {
                [self commitText:@"?" withTrailingSpace:NO recordLearning:NO client:sender];
                [self resetContext];
                return NO;
            }
            if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
                [self commitText:[self composedBuffer] withTrailingSpace:NO recordLearning:YES client:sender];
            } else {
                [self commitText:[self originalBuffer] withTrailingSpace:NO recordLearning:NO client:sender];
            }
            return YES;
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
            if ([self ownsSharedCandidates] && [sharedCandidates isVisible]) {
                [sharedCandidates hide];
            }
            return NO;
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

    BOOL isCandidatesVisible = [self ownsSharedCandidates] && [sharedCandidates isVisible];
    if (isCandidatesVisible && hasBufferedText) {
        if (keyCode == KEY_ARROW_DOWN) {
            [self ensureCandidatesUpToDate];
            if (!_hasNavigatedCandidates) {
                _hasNavigatedCandidates = YES;
                if (_autoCommitDefault && _candidates.count > 1) {
                    // Candidate #1 is already visually highlighted in IMKCandidates; advance directly to #2.
                    [sharedCandidates moveDown:self];
                    _currentCandidateIndex = MIN(2, (NSInteger)_candidates.count);
                } else {
                    _currentCandidateIndex = 1;
                    if (_candidates.count > 0) {
                        [self setComposedBuffer:_candidates.firstObject];
                        [self showPreeditString:_candidates.firstObject];
                    }
                }
            } else {
                [sharedCandidates moveDown:self];
                _currentCandidateIndex = MIN(_currentCandidateIndex + 1, (NSInteger)_candidates.count);
            }
            return YES;
        }

        if (keyCode == KEY_ARROW_UP) {
            _hasNavigatedCandidates = YES;
            [sharedCandidates moveUp:self];
            _currentCandidateIndex = MAX(_currentCandidateIndex - 1, 1);
            return YES;
        }

        if (keyCode == KEY_PAGE_DOWN) {
            _hasNavigatedCandidates = YES;
            [sharedCandidates pageDown:self];
            return YES;
        }

        if (keyCode == KEY_PAGE_UP) {
            _hasNavigatedCandidates = YES;
            [sharedCandidates pageUp:self];
            return YES;
        }
    }

    if (keyCode == KEY_TAB || keyCode == KEY_ARROW_LEFT || keyCode == KEY_ARROW_RIGHT ||
        keyCode == KEY_HOME || keyCode == KEY_END) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        if (hasBufferedText) {
            [self commitComposition:sender];
        }
        if (keyCode != KEY_TAB) {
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
    if (IsFrenchInputLetter(ch) || ([bufferedText hasPrefix:@"?"] && IsReverseLookupQueryChar(ch))) {
        _swallowNextSpaceAfterPunctuation = NO;
        [self originalBufferAppend:characters client:sender];
        [self refreshCandidateWindow];
        return YES;
    }

    // Start provisional offline reverse-lookup mode when "?" is typed with an empty buffer;
    // do not open the candidate panel until at least one query character follows "?".
    if (!hasBufferedText && [characters isEqualToString:@"?"]) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        [self originalBufferAppend:@"?" client:sender];
        return YES;
    }

    if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch]) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (!hasBufferedText) {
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

        if (isCandidatesVisible) {
            [self ensureCandidatesUpToDate];
            NSInteger pressedNumber = characters.integerValue;
            NSInteger pageSize = 9;
            if (pressedNumber >= 1 && pressedNumber <= pageSize) {
                NSString *candidate = nil;
                if (sharedCandidates) {
                    NSInteger ident = [sharedCandidates candidateIdentifierAtLineNumber:pressedNumber - 1];
                    if (ident != NSNotFound && ident >= 0 && [sharedCandidates selectCandidateWithIdentifier:ident]) {
                        candidate = [sharedCandidates selectedCandidateString].string;
                    }
                }
                if (candidate.length == 0) {
                    NSInteger selectedCandidateIndex = MAX(_currentCandidateIndex - 1, 0);
                    NSInteger pageStartIndex = (selectedCandidateIndex / pageSize) * pageSize;
                    NSInteger candidateIndex = pageStartIndex + pressedNumber - 1;
                    if (candidateIndex < (NSInteger)_candidates.count) {
                        candidate = _candidates[candidateIndex];
                    }
                }
                if (candidate.length > 0) {
                    NSString *cleanCand = [ConversionEngine stripCandidateAnnotation:candidate];
                    BOOL addSpace = [preference boolForKey:@"commitWordWithSpace"];
                    [self commitText:cleanCand withTrailingSpace:addSpace recordLearning:YES client:sender];
                    return YES;
                }
            }
        }

        NSString *literalWithDigit = [bufferedText stringByAppendingString:characters];
        [self commitText:literalWithDigit withTrailingSpace:NO recordLearning:NO client:sender];
        return YES;
    }

    if (hasBufferedText && ([self isFrenchApostrophe:characters] || [characters isEqualToString:@"-"])) {
        _swallowNextSpaceAfterPunctuation = NO;
        _recentDirectDigits = nil;
        NSString *extension = [characters isEqualToString:@"-"] ? @"-" : @"’";
        [self originalBufferAppend:extension client:sender];
        [self refreshCandidateWindow];
        return YES;
    }

    if ([[NSCharacterSet punctuationCharacterSet] characterIsMember:ch] ||
        [[NSCharacterSet symbolCharacterSet] characterIsMember:ch]) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            [self commitFrenchPunctuation:characters client:sender];
            return YES;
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
    NSString *original = [self originalBuffer];
    BOOL isTechnical = IsTechnicalLiteralPunctuation(punctuation) ||
                       HasMixedInternalCamelCase(original) ||
                       ([punctuation isEqualToString:@":"] && IsURISchemeOrHostPrefix(original));

    BOOL shouldLearn = NO;
    NSString *text = nil;
    if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
        text = [self composedBuffer];
        shouldLearn = YES;
    } else if (isTechnical) {
        text = original;
    } else {
        text = [self resolvedTextForAutoCommitWithLearning:&shouldLearn];
    }
    if (text.length == 0)
        text = original;

    NSString *cleanText = [ConversionEngine stripCandidateAnnotation:text];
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
    if (!isTechnical && [spacedPunctuation containsObject:punctuation] && ![original isEqualToString:@"?"]) {
        punctSuffix = [NSString stringWithFormat:@"\u202F%@ ", punctuation];
        insertedTrailingSpace = YES;
    } else if ([punctuation isEqualToString:@","]) {
        punctSuffix = [NSString stringWithFormat:@"%@ ", punctuation];
        insertedTrailingSpace = YES;
    }

    _recentDirectDigits = nil;
    id targetClient = sender ?: _currentClient ?: [self client];
    if (!isTechnical && ![original hasPrefix:@"?"] &&
        [self tryApplyPrecedingArticleCorrectionForWord:cleanText
                                          originalInput:original
                                         trailingSuffix:punctSuffix
                                                 client:targetClient]) {
        [self reset];
        _swallowNextSpaceAfterPunctuation = insertedTrailingSpace;
        if ([sentenceEndings containsObject:punctuation] && !preserveAbbreviationContext)
            [self resetContext];
        return;
    }

    [self recordCommittedWord:cleanText];
    NSString *finalOut = [cleanText stringByAppendingString:punctSuffix];
    [targetClient insertText:finalOut replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    _lastCommittedSurfaceWord = [cleanText copy];
    _lastCommittedRawOutput = [finalOut copy];
    [self reset];
    _swallowNextSpaceAfterPunctuation = insertedTrailingSpace;
    if ([sentenceEndings containsObject:punctuation] && !preserveAbbreviationContext)
        [self resetContext];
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
    [self commitText:target withTrailingSpace:NO recordLearning:shouldLearn client:(sender ?: _currentClient)];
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
        [sharedCandidates clearSelection];
        [sharedCandidates hide];
        [sharedCandidates setCandidateData:@[]];
    }
}

- (void)resetContext {
    [_recentWords removeAllObjects];
    _recentDirectDigits = nil;
    _lastCommittedSurfaceWord = nil;
    _lastCommittedRawOutput = nil;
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
    _currentCandidateIndex = 1;
    _hasNavigatedCandidates = NO;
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

- (void)candidateSelected:(NSAttributedString *)candidateString {
    NSString *cleanCandidate = [ConversionEngine stripCandidateAnnotation:candidateString.string];
    [self setComposedBuffer:cleanCandidate];
    BOOL addSpace = [preference boolForKey:@"commitWordWithSpace"];
    [self commitText:cleanCandidate withTrailingSpace:addSpace recordLearning:YES client:_currentClient];
}

- (void)_updateComposedBuffer:(NSAttributedString *)candidateString {
    [self setComposedBuffer:[ConversionEngine stripCandidateAnnotation:candidateString.string]];
}

- (void)applyKeyboardLayoutForClient:(id)sender {
    if (!sender)
        return;
    NSString *layoutPref = [preference stringForKey:@"keyboardLayout"] ?: @"us";
    NSString *layoutIdentifier = KeyboardLayoutIdentifierMap()[layoutPref];
    if (layoutIdentifier) {
        [sender overrideKeyboardWithKeyboardNamed:layoutIdentifier];
    }
}

- (void)activateServer:(id)sender {
    _currentClient = sender;
    sActiveController = self;
    [self applyKeyboardLayoutForClient:sender];

    _currentCandidateIndex = 1;
    _deadKeyState = 0;
    _swallowNextSpaceAfterPunctuation = NO;
    if (!_candidates)
        _candidates = [[NSMutableArray alloc] init];
    if (!_recentWords)
        _recentWords = [[NSMutableArray alloc] init];

    if (![preference boolForKey:@"hasShownOnboarding"]) {
        [preference setBool:YES forKey:@"hasShownOnboarding"];
        [self showIMEPreferences:sender];
    }
}

- (void)deactivateServer:(id)sender {
    if ([self originalBuffer].length > 0) {
        [self commitComposition:(sender ?: _currentClient)];
    }
    [self reset];
    _recentDirectDigits = nil;
    if (sActiveController == self) {
        sActiveController = nil;
    }
}

- (NSMenu *)menu {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [NSApp.delegate performSelector:NSSelectorFromString(@"menu")];
#pragma clang diagnostic pop
}

- (void)showIMEPreferences:(id)sender {
    NSUInteger port = [WebServer sharedServer].port ?: 62718;
    [self openUrl:[NSString stringWithFormat:@"http://localhost:%lu/index.html", (unsigned long)port]];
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
