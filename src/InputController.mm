#import <AppKit/NSSpellChecker.h>
#import <CoreServices/CoreServices.h>

#import "InputApplicationDelegate.h"
#import "InputController.h"
#import "WebServer.h"

extern IMKCandidates *sharedCandidates;
extern NSUserDefaults *preference;
extern ConversionEngine *engine;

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

static BOOL IsFrenchInputLetter(unichar ch) {
    if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z'))
        return YES;
    // Accept directly typed French/Latin accented letters (e.g. é, è, ç, à, ù, œ, æ on AZERTY
    // or via Option dead-keys) so mid-word accented characters extend composition cleanly.
    if (ch >= 0x00C0 && ch <= 0x024F) {
        return [[NSCharacterSet letterCharacterSet] characterIsMember:ch];
    }
    return NO;
}

static BOOL IsTechnicalLiteralPunctuation(NSString *punctuation) {
    static NSSet *technical;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        technical = [NSSet setWithArray:@[ @"@", @"/", @"\\", @"_", @"~" ]];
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

@interface InputController ()

- (void)showIMEPreferences:(id)sender;
- (void)clickAbout:(NSMenuItem *)sender;
- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender;
- (BOOL)isFrenchApostrophe:(NSString *)characters;

@end

@implementation InputController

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
        // Commit any active preedit cleanly before passing Command/Control shortcuts
        // (such as Cmd+A, Cmd+C, Cmd+Z, Ctrl+A) through to the host application.
        if (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
            if (hasBufferedText) {
                [self commitComposition:sender];
            }
            _swallowNextSpaceAfterPunctuation = NO;
            return NO;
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

- (void)ensureCandidatesUpToDate {
    NSString *originalInput = [self originalBuffer];
    if (originalInput.length == 0) {
        _candidates = [[NSMutableArray alloc] init];
        _autoCommitDefault = NO;
        _candidatesSnapshotInput = @"";
        return;
    }
    if (![_candidatesSnapshotInput isEqualToString:originalInput] || !_candidates) {
        BOOL autoCommit = NO;
        NSArray *list = [engine getFrenchCandidates:originalInput
                                            context:[self recentContext]
                                  autoCommitDefault:&autoCommit];
        _candidates = [NSMutableArray arrayWithArray:list];
        _autoCommitDefault = autoCommit;
        _candidatesSnapshotInput = [originalInput copy];
    }
}

// Plan A resolution:
// - If the user explicitly navigated candidates with arrow keys, commit their highlighted choice
//   and record it for personal learning.
// - Otherwise, auto-convert only when ConversionEngine flagged a high-confidence match
//   (substitution, learned choice, exact dictionary/compound word, valid elision, or active
//   contextual grammar match), without recording passive Space presses into word_selections.
// - Unknown words, English words, and unfinished prefixes without an exact/contextual match
//   commit literally as typed instead of being silently rewritten into unrelated French words.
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

- (void)commitText:(NSString *)text
    withTrailingSpace:(BOOL)addSpace
       recordLearning:(BOOL)recordLearning
               client:(id)sender {
    NSString *original = [self originalBuffer];
    if (text.length == 0)
        text = original;

    if (recordLearning && original.length > 0) {
        [engine recordWordSelection:text forInput:original];
    }
    [self recordCommittedWord:text];

    NSString *output = text;
    if (addSpace && output.length > 0) {
        unichar firstChar = [output characterAtIndex:0];
        unichar lastChar = [output characterAtIndex:output.length - 1];
        if (![[NSCharacterSet decimalDigitCharacterSet] characterIsMember:firstChar] &&
            lastChar != '\'' && lastChar != 0x2019) {
            output = [NSString stringWithFormat:@"%@ ", output];
        }
    }

    _swallowNextSpaceAfterPunctuation = NO;
    [sender insertText:output replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    [self reset];
}

- (BOOL)onKeyEvent:(NSEvent *)event client:(id)sender {
    _currentClient = sender;
    NSInteger keyCode = event.keyCode;
    NSString *characters = event.characters;

    NSString *bufferedText = [self originalBuffer];
    BOOL hasBufferedText = bufferedText && bufferedText.length > 0;

    if (keyCode == KEY_DELETE || keyCode == KEY_FORWARD_DELETE) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText && keyCode == KEY_DELETE) {
            return [self deleteBackward:sender];
        }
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
        if (_swallowNextSpaceAfterPunctuation) {
            _swallowNextSpaceAfterPunctuation = NO;
            return YES;
        }
        return NO;
    }

    if (keyCode == KEY_RETURN || keyCode == KEY_KEYPAD_ENTER) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            // Plan A: Return commits raw literal input unless the user explicitly navigated
            // the candidate list with the arrow keys.
            if (_hasNavigatedCandidates && [self composedBuffer].length > 0) {
                [self commitText:[self composedBuffer] withTrailingSpace:NO recordLearning:YES client:sender];
            } else {
                [self commitText:[self originalBuffer] withTrailingSpace:NO recordLearning:NO client:sender];
            }
            return YES;
        }
        [self resetContext];
        return NO;
    }

    if (keyCode == KEY_ESC) {
        _swallowNextSpaceAfterPunctuation = NO;
        // Only intercept Escape while actively composing text; never swallow global Escape in
        // editors/dialogs or overwrite an active document selection when the buffer is empty.
        if (!hasBufferedText) {
            if ([sharedCandidates isVisible]) {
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

    BOOL isCandidatesVisible = [sharedCandidates isVisible];
    if (isCandidatesVisible && hasBufferedText) {
        if (keyCode == KEY_ARROW_DOWN) {
            _hasNavigatedCandidates = YES;
            [sharedCandidates moveDown:self];
            _currentCandidateIndex = MIN(_currentCandidateIndex + 1, (NSInteger)_candidates.count);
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

    // Navigation keys that move the caret out of the current word must commit the active
    // buffer first so marked text is never left dangling at the old cursor position.
    if (keyCode == KEY_TAB || keyCode == KEY_ARROW_LEFT || keyCode == KEY_ARROW_RIGHT ||
        keyCode == KEY_HOME || keyCode == KEY_END) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            [self commitComposition:sender];
        }
        if (keyCode != KEY_TAB) {
            [self resetContext];
        }
        return NO;
    }

    if (characters.length == 0)
        return NO;

    unichar ch = [characters characterAtIndex:0];
    if (IsFrenchInputLetter(ch)) {
        _swallowNextSpaceAfterPunctuation = NO;
        [self originalBufferAppend:characters client:sender];

        [sharedCandidates updateCandidates];
        [sharedCandidates show:kIMKLocateCandidatesBelowHint];
        return YES;
    }

    if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch]) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (!hasBufferedText) {
            return NO;
        }

        if (isCandidatesVisible) {
            [self ensureCandidatesUpToDate];
            NSInteger pressedNumber = characters.integerValue;
            NSInteger pageSize = 9;
            if (pressedNumber >= 1 && pressedNumber <= pageSize) {
                NSInteger selectedCandidateIndex = MAX(_currentCandidateIndex - 1, 0);
                NSInteger pageStartIndex = (selectedCandidateIndex / pageSize) * pageSize;
                NSInteger candidateIndex = pageStartIndex + pressedNumber - 1;
                if (candidateIndex < (NSInteger)_candidates.count) {
                    NSString *candidate = _candidates[candidateIndex];
                    BOOL addSpace = [preference boolForKey:@"commitWordWithSpace"];
                    if ([self server]) {
                        [self cancelComposition];
                    }
                    [self commitText:candidate withTrailingSpace:addSpace recordLearning:YES client:sender];
                    return YES;
                }
            }
        }

        // Never swallow digits that don't correspond to an active candidate slot (such as 0,
        // or 8 when only 2 candidates exist): commit the word literally and append the digit.
        NSString *literalWithDigit = [[self originalBuffer] stringByAppendingString:characters];
        [self commitText:literalWithDigit withTrailingSpace:NO recordLearning:NO client:sender];
        return YES;
    }

    if (hasBufferedText && ([self isFrenchApostrophe:characters] || [characters isEqualToString:@"-"])) {
        _swallowNextSpaceAfterPunctuation = NO;
        NSString *extension = [characters isEqualToString:@"-"] ? @"-" : @"’";
        [self originalBufferAppend:extension client:sender];
        [sharedCandidates updateCandidates];
        [sharedCandidates show:kIMKLocateCandidatesBelowHint];
        return YES;
    }

    if ([[NSCharacterSet punctuationCharacterSet] characterIsMember:ch] ||
        [[NSCharacterSet symbolCharacterSet] characterIsMember:ch]) {
        _swallowNextSpaceAfterPunctuation = NO;
        if (hasBufferedText) {
            [self commitFrenchPunctuation:characters client:sender];
            return YES;
        }
    }

    _swallowNextSpaceAfterPunctuation = NO;
    return NO;
}

- (BOOL)isFrenchApostrophe:(NSString *)characters {
    return [characters isEqualToString:@"'"] || [characters isEqualToString:@"‘"] || [characters isEqualToString:@"’"];
}

- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender {
    NSString *original = [self originalBuffer];
    BOOL isTechnical = IsTechnicalLiteralPunctuation(punctuation) ||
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

    if (shouldLearn && original.length > 0) {
        [engine recordWordSelection:text forInput:original];
    }
    [self recordCommittedWord:text];

    NSSet *spacedPunctuation = [NSSet setWithArray:@[ @";", @":", @"!", @"?" ]];
    NSSet *sentenceEndings = [NSSet setWithArray:@[ @".", @"!", @"?" ]];
    BOOL insertedTrailingSpace = NO;

    if (!isTechnical && [spacedPunctuation containsObject:punctuation]) {
        text = [NSString stringWithFormat:@"%@\u202F%@ ", text, punctuation];
        insertedTrailingSpace = YES;
    } else if ([punctuation isEqualToString:@","]) {
        text = [NSString stringWithFormat:@"%@%@ ", text, punctuation];
        insertedTrailingSpace = YES;
    } else {
        // Periods (".") and technical symbols do not force a trailing space so filenames
        // ("README.md"), domains ("github.com"), emails, and line-final sentences work cleanly.
        text = [text stringByAppendingString:punctuation];
    }

    [sender insertText:text replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    [self reset];
    _swallowNextSpaceAfterPunctuation = insertedTrailingSpace;
    if ([sentenceEndings containsObject:punctuation])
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
            [sharedCandidates updateCandidates];
            [sharedCandidates show:kIMKLocateCandidatesBelowHint];
        } else {
            [self reset];
        }
        return YES;
    }
    return NO;
}

// Invoked by macOS InputMethodKit when focus leaves the active text field (e.g. mouse click
// elsewhere or app switch). Commits cleanly without appending an unwanted trailing space.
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
    _hasNavigatedCandidates = NO;
    _autoCommitDefault = NO;
    _candidatesSnapshotInput = nil;
    _swallowNextSpaceAfterPunctuation = NO;
    [sharedCandidates clearSelection];
    [sharedCandidates hide];
    _candidates = [[NSMutableArray alloc] init];
    [sharedCandidates setCandidateData:@[]];
}

- (void)resetContext {
    [_recentWords removeAllObjects];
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
    NSSet *elidedPrefixes = [NSSet setWithArray:@[ @"c'", @"d'", @"j'", @"l'", @"m'", @"n'", @"qu'", @"s'", @"t'", @"jusqu'", @"lorsqu'", @"puisqu'" ]];
    if ([elidedPrefixes containsObject:normalized]) {
        [_recentWords addObject:normalized];
        while (_recentWords.count > MAX_RECENT_WORDS)
            [_recentWords removeObjectAtIndex:0];
        return;
    }

    trimmed = [trimmed stringByTrimmingCharactersInSet:[NSCharacterSet punctuationCharacterSet]];
    if (trimmed.length == 0)
        return;

    // Multi-word committed expressions (such as "parce que", "bien sûr", "tout à fait")
    // should record each lexical token in order.
    if ([trimmed containsString:@" "]) {
        for (NSString *part in [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
            if (part.length > 0)
                [self recordCommittedWord:part];
        }
        return;
    }

    // French elisions (j’aime, qu’il) and hyphenated compounds (peut-être) are single lexical context items.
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
    NSDictionary *attrs = [self markForStyle:kTSMHiliteSelectedRawText atRange:NSMakeRange(0, input.length)];
    NSAttributedString *attrString;

    NSString *originalBuff = [NSString stringWithString:[self originalBuffer]];
    if ([input.lowercaseString hasPrefix:originalBuff.lowercaseString]) {
        attrString = [[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@%@", originalBuff, [input substringFromIndex:originalBuff.length]]
                attributes:attrs];
    } else {
        attrString = [[NSAttributedString alloc] initWithString:input attributes:attrs];
    }

    [_currentClient setMarkedText:attrString
                   selectionRange:NSMakeRange(input.length, 0)
                 replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
}

- (void)originalBufferAppend:(NSString *)input client:(id)sender {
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
    NSString *originalInput = [self originalBuffer];
    BOOL autoCommit = NO;
    NSArray *result = [engine getFrenchCandidates:originalInput
                                          context:[self recentContext]
                                autoCommitDefault:&autoCommit];
    _candidates = [NSMutableArray arrayWithArray:result];
    _autoCommitDefault = autoCommit;
    _candidatesSnapshotInput = [originalInput copy];
    _currentCandidateIndex = 1;
    _hasNavigatedCandidates = NO;
    return result;
}

- (void)candidateSelectionChanged:(NSAttributedString *)candidateString {
    [self _updateComposedBuffer:candidateString];

    NSUInteger selectedIndex = [_candidates indexOfObject:candidateString.string];
    if (selectedIndex != NSNotFound)
        _currentCandidateIndex = (NSInteger)selectedIndex + 1;

    if (_hasNavigatedCandidates)
        [self showPreeditString:candidateString.string];

    _insertionIndex = [self originalBuffer].length;
}

- (void)candidateSelected:(NSAttributedString *)candidateString {
    [self _updateComposedBuffer:candidateString];
    BOOL addSpace = [preference boolForKey:@"commitWordWithSpace"];
    [self commitText:candidateString.string withTrailingSpace:addSpace recordLearning:YES client:_currentClient];
}

- (void)_updateComposedBuffer:(NSAttributedString *)candidateString {
    [self setComposedBuffer:candidateString.string];
}

- (void)applyKeyboardLayoutForClient:(id)sender {
    if (!sender)
        return;
    NSString *layoutPref = [preference stringForKey:@"keyboardLayout"] ?: @"us";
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
    NSString *layoutIdentifier = layoutMap[layoutPref];
    if (layoutIdentifier) {
        [sender overrideKeyboardWithKeyboardNamed:layoutIdentifier];
    }
}

- (void)activateServer:(id)sender {
    _currentClient = sender;
    [self applyKeyboardLayoutForClient:sender];

    _currentCandidateIndex = 1;
    _candidates = [[NSMutableArray alloc] init];
    _recentWords = [[NSMutableArray alloc] init];

    if (![preference boolForKey:@"hasShownOnboarding"]) {
        [preference setBool:YES forKey:@"hasShownOnboarding"];
        [self showIMEPreferences:sender];
    }
}

- (void)deactivateServer:(id)sender {
    [self reset];
    [self resetContext];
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
