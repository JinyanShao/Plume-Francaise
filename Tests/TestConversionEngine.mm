#import "ConversionEngine.h"
#import "InputApplicationDelegate.h"
#import "InputController.h"
#import "PlumeCandidateWindow.h"
#import <XCTest/XCTest.h>

extern NSUserDefaults *preference;

@interface InputController (Tests)
- (BOOL)onKeyEvent:(NSEvent *)event client:(id)sender;
- (NSArray *)candidates:(id)sender;
- (void)candidateSelectionChanged:(NSAttributedString *)candidateString;
- (void)candidateSelected:(NSAttributedString *)candidateString;
- (void)commitFrenchPunctuation:(NSString *)punctuation client:(id)sender;
- (void)activateServer:(id)sender;
- (void)deactivateServer:(id)sender;
- (void)showIMEPreferences:(id)sender;
@end

@interface FakeInsertClient : NSObject
@property(nonatomic, copy) NSString *insertedText;
@property(nonatomic, copy) NSString *markedText;
@property(nonatomic, copy) NSString *overriddenKeyboardLayout;
@property(nonatomic) NSInteger insertCallCount;
@property(nonatomic) NSInteger clearMarkedTextCallCount;
@property(nonatomic) BOOL simulateMarkedRangeInDocument;
@property(nonatomic) NSRange markedRangeValue;
@property(nonatomic) NSRange simulatedStaleSelectedRange;
@property(nonatomic, strong) NSMutableString *documentBuffer;
@property(nonatomic, copy) void (^onBeforeInsertText)(void);
@end

@implementation FakeInsertClient
- (instancetype)init {
    self = [super init];
    if (self) {
        _documentBuffer = [NSMutableString string];
        _markedRangeValue = NSMakeRange(NSNotFound, 0);
        _simulatedStaleSelectedRange = NSMakeRange(NSNotFound, 0);
    }
    return self;
}
- (NSRange)markedRange {
    return self.markedRangeValue;
}
- (NSRange)selectedRange {
    if (self.simulatedStaleSelectedRange.location != NSNotFound) {
        return self.simulatedStaleSelectedRange;
    }
    return NSMakeRange(self.documentBuffer.length, 0);
}
- (NSString *)stringFromRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    if (range.location == NSNotFound || NSMaxRange(range) > self.documentBuffer.length) {
        return nil;
    }
    if (actualRange) {
        *actualRange = range;
    }
    return [self.documentBuffer substringWithRange:range];
}
- (void)insertText:(id)aString replacementRange:(NSRange)replacementRange {
    if (self.onBeforeInsertText) {
        self.onBeforeInsertText();
    }
    NSString *str = [aString isKindOfClass:[NSAttributedString class]] ? [(NSAttributedString *)aString string] : aString;
    self.insertedText = str;
    self.insertCallCount++;
    if (str) {
        NSRange effectiveRange = replacementRange;
        if (effectiveRange.location == NSNotFound && self.markedRangeValue.location != NSNotFound) {
            effectiveRange = self.markedRangeValue;
        }
        if (effectiveRange.location != NSNotFound && NSMaxRange(effectiveRange) <= self.documentBuffer.length) {
            [self.documentBuffer replaceCharactersInRange:effectiveRange withString:str];
        } else {
            [self.documentBuffer appendString:str];
        }
    }
    self.markedRangeValue = NSMakeRange(NSNotFound, 0);
}
- (void)insertText:(id)aString {
    [self insertText:aString replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
}
- (void)setMarkedText:(id)aString selectionRange:(NSRange)selectionRange replacementRange:(NSRange)replacementRange {
    NSString *str = [aString isKindOfClass:[NSAttributedString class]] ? [(NSAttributedString *)aString string] : aString;
    self.markedText = str;
    if (str.length == 0) {
        self.clearMarkedTextCallCount++;
    }
    if (self.simulateMarkedRangeInDocument) {
        NSRange target = self.markedRangeValue;
        if (target.location == NSNotFound || NSMaxRange(target) > self.documentBuffer.length) {
            target = NSMakeRange(self.documentBuffer.length, 0);
        }
        [self.documentBuffer replaceCharactersInRange:target withString:(str ?: @"")];
        if (str.length > 0) {
            self.markedRangeValue = NSMakeRange(target.location, str.length);
        } else {
            self.markedRangeValue = NSMakeRange(NSNotFound, 0);
        }
    }
}
- (void)overrideKeyboardWithKeyboardNamed:(NSString *)keyboardUniqueName {
    self.overriddenKeyboardLayout = keyboardUniqueName;
}
@end

@interface TestInputController : InputController
@property(nonatomic, copy) NSString *lastPreeditString;
@property(nonatomic) NSInteger preeditCallCount;
@property(nonatomic) NSInteger onboardingShownCount;
- (NSInteger)insertionIndex;
- (NSInteger)currentCandidateIndex;
- (void)setCurrentCandidateIndex:(NSInteger)index;
- (void)setHasNavigatedCandidates:(BOOL)navigated;
@end

@implementation TestInputController

- (void)showPreeditString:(NSString *)input {
    self.lastPreeditString = input;
    self.preeditCallCount++;
    if ([_currentClient isKindOfClass:[FakeInsertClient class]] &&
        [(FakeInsertClient *)_currentClient simulateMarkedRangeInDocument]) {
        [_currentClient setMarkedText:input
                       selectionRange:NSMakeRange(input.length, 0)
                     replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    }
}

- (void)showIMEPreferences:(id)sender {
    self.onboardingShownCount++;
}

- (NSInteger)insertionIndex {
    return _insertionIndex;
}

- (NSInteger)currentCandidateIndex {
    return _currentCandidateIndex;
}

- (void)setCurrentCandidateIndex:(NSInteger)index {
    _currentCandidateIndex = index;
}

- (void)setHasNavigatedCandidates:(BOOL)navigated {
    _hasNavigatedCandidates = navigated;
}

@end

static NSEvent *KeyDownEvent(NSString *chars, unsigned short keyCode) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown
                            location:NSZeroPoint
                       modifierFlags:0
                           timestamp:0
                        windowNumber:0
                             context:nil
                          characters:chars
         charactersIgnoringModifiers:chars
                           isARepeat:NO
                             keyCode:keyCode];
}

@interface TestConversionEngine : XCTestCase
@property ConversionEngine *engine;
@end

@implementation TestConversionEngine

- (void)setUp {
    self.engine = [ConversionEngine sharedEngine];
}

- (void)tearDown {
    [preference setObject:@"unspecified" forKey:@"genderAgreement"];
    [preference setObject:@"us" forKey:@"keyboardLayout"];
    [preference setBool:YES forKey:@"commitWordWithSpace"];
    [preference setBool:YES forKey:@"learnerMode"];
    [preference setBool:YES forKey:@"hasCompletedInitialSetup"];
    [preference removeObjectForKey:@"hasShownOnboarding"];
}

- (void)testAccentCandidates {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ecole"].firstObject, @"école");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ca"].firstObject, @"ça");
    XCTAssertTrue([[self.engine getFrenchCandidates:@"etre"] containsObject:@"être"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"hotel"] containsObject:@"hôtel"]);
}

- (void)testUppercaseAndAllCapsAccentCandidates {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"Ecole"].firstObject, @"École");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ECOLE"].firstObject, @"ÉCOLE");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"CA"].firstObject, @"ÇA");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"CETAIT"].firstObject, @"C’ÉTAIT");
}

- (void)testProperNounsAndCompoundsResolveCleanly {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"france"].firstObject, @"France");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"France"].firstObject, @"France");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"europe"].firstObject, @"Europe");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"quebec"].firstObject, @"Québec");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"chasles"].firstObject, @"Chasles");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"aujourdhui"].firstObject, @"aujourd’hui");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"peutetre"].firstObject, @"peut-être");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"c'"].firstObject, @"c’");
}

- (void)testElisionsRestoreAccentsAndRejectBogusConsonantSplits {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"lhomme"].firstObject, @"l’homme");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"jaime"].firstObject, @"j’aime");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"quil"].firstObject, @"qu’il");

    // Accented words after an elision must keep their French accents.
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cetait"].firstObject, @"c’était");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"c'etait"].firstObject, @"c’était");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"lecole"].firstObject, @"l’école");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"l'ecole"].firstObject, @"l’école");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"detre"].firstObject, @"d’être");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"jespere"].firstObject, @"j’espère");

    // Invalid consonant or low-frequency noise splits must never produce bogus elisions.
    XCTAssertFalse([[self.engine getFrenchCandidates:@"ts"] containsObject:@"t’s"]);
    XCTAssertFalse([[self.engine getFrenchCandidates:@"tion"] containsObject:@"t’ion"]);
    XCTAssertFalse([[self.engine getFrenchCandidates:@"shi"] containsObject:@"s’hi"]);
    XCTAssertFalse([[self.engine getFrenchCandidates:@"shou"] containsObject:@"s’hou"]);
}

- (void)testElisionsWorkWhenApostropheIsAlreadyTyped {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"c’est"].firstObject, @"c’est");
    XCTAssertTrue([[self.engine getFrenchCandidates:@"l’homme"] containsObject:@"l’homme"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"qu’il"] containsObject:@"qu’il"]);
    XCTAssertNoThrow([self.engine getFrenchCandidates:@"c’"]);
}

- (void)testCommonPrefixMatchBeatsRareElision {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"mo"].firstObject, @"mon");
}

- (void)testContextPredictionAndMultiLetterAccentedPrefix {
    NSArray *predictions = [self.engine predictFrenchWordsForContext:@"je suis" prefixFilter:@"h" maxResults:5];
    XCTAssertEqualObjects(predictions.firstObject, @"heureux");

    NSArray *accentedSingle = [self.engine predictFrenchWordsForContext:@"je suis" prefixFilter:@"d" maxResults:5];
    XCTAssertEqualObjects(accentedSingle.firstObject, @"désolé");

    // Multi-letter unaccented prefix "de" must still match accented "désolé" via next_word_normalized.
    NSArray *accentedMulti = [self.engine predictFrenchWordsForContext:@"je suis" prefixFilter:@"de" maxResults:5];
    XCTAssertEqualObjects(accentedMulti.firstObject, @"désolé");
}

- (void)testShortWordContextDisambiguatesHomographs {
    // Standalone "a" defaults to preposition "à", whereas subject/existential contexts pick verb "a".
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a"].firstObject, @"à");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"il" autoCommitDefault:NULL].firstObject, @"a");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"elle" autoCommitDefault:NULL].firstObject, @"a");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"il y" autoCommitDefault:NULL].firstObject, @"a");

    // Other high-frequency French homograph disambiguations:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ou" context:@"d'" autoCommitDefault:NULL].firstObject, @"où");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"du" context:@"j'ai" autoCommitDefault:NULL].firstObject, @"dû");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"sur" context:@"bien" autoCommitDefault:NULL].firstObject, @"sûr");
}

- (void)testConsumedSubjectClauseDoesNotHijackSubsequentNouns {
    // Once a preposition like "dans" follows "je suis", "je" no longer governs the upcoming word,
    // so typing "trav" suggests noun prefixes ("travail") rather than 1st-person conjugated forms.
    NSArray *candidates = [self.engine getFrenchCandidates:@"trav" context:@"je suis dans" autoCommitDefault:NULL];
    XCTAssertEqualObjects(candidates.firstObject, @"travail");
}

- (void)testPredictionLimit {
    NSArray *predictions = [self.engine predictFrenchWordsForContext:@"je suis" prefixFilter:@"" maxResults:3];
    XCTAssertEqual(predictions.count, 3);
}

- (void)testCommonVerbConjugations {
    NSArray *forms = [self.engine getFrenchConjugations:@"aller" maxResults:10];
    XCTAssertTrue([forms containsObject:@"vais"]);
    XCTAssertTrue([forms containsObject:@"vas"]);
    XCTAssertTrue([forms containsObject:@"va"]);
    XCTAssertTrue([forms containsObject:@"allons"]);
}

- (void)testEssentialVerbConjugations {
    XCTAssertTrue([[self.engine getFrenchConjugations:@"etre" context:@"je" maxResults:40] containsObject:@"suis"]);
    XCTAssertTrue([[self.engine getFrenchConjugations:@"pouv" context:@"je" maxResults:40] containsObject:@"peux"]);
    XCTAssertTrue([[self.engine getFrenchConjugations:@"prend" context:@"nous" maxResults:40] containsObject:@"prenons"]);
    XCTAssertTrue([[self.engine getFrenchConjugations:@"mett" context:@"vous" maxResults:40] containsObject:@"mettez"]);

    NSArray *falloirForms = [self.engine getFrenchConjugations:@"falloir" context:@"il" maxResults:10];
    XCTAssertTrue([falloirForms containsObject:@"faut"]);
    XCTAssertTrue([falloirForms containsObject:@"fallait"]);
    XCTAssertTrue([falloirForms containsObject:@"faudra"]);
    XCTAssertTrue([falloirForms containsObject:@"a fallu"]);
}

- (void)testConjugationsIncludeFourTenses {
    NSArray *forms = [self.engine getFrenchConjugations:@"aller" context:@"je" maxResults:30];
    XCTAssertTrue([forms containsObject:@"vais"]);
    XCTAssertTrue([forms containsObject:@"allais"]);
    XCTAssertTrue([forms containsObject:@"irai"]);
    XCTAssertTrue([forms containsObject:@"suis allé"]);
}

- (void)testCompoundPastSupportsDualAuxiliaries {
    NSArray *sortirForms = [self.engine getFrenchConjugations:@"sortir" context:@"je" maxResults:40];
    XCTAssertTrue([sortirForms containsObject:@"suis sorti"]);
    XCTAssertTrue([sortirForms containsObject:@"ai sorti"]);

    NSArray *monterForms = [self.engine getFrenchConjugations:@"monter" context:@"elle" maxResults:40];
    XCTAssertTrue([monterForms containsObject:@"est montée"]);
    XCTAssertTrue([monterForms containsObject:@"a monté"]);

    NSArray *passerForms = [self.engine getFrenchConjugations:@"passer" context:@"nous" maxResults:40];
    XCTAssertTrue([passerForms containsObject:@"sommes passés"]);
    XCTAssertTrue([passerForms containsObject:@"avons passé"]);

    NSArray *venirForms = [self.engine getFrenchConjugations:@"venir" context:@"je" maxResults:40];
    XCTAssertTrue([venirForms containsObject:@"suis venu"]);
    XCTAssertFalse([venirForms containsObject:@"ai venu"]);
}

- (void)testAuxiliaryAlreadyTypedSuggestsBareParticiple {
    NSArray *etreForms = [self.engine getFrenchConjugations:@"all" context:@"je suis" maxResults:8];
    XCTAssertEqualObjects(etreForms.firstObject, @"allé");

    NSArray *avoirForms = [self.engine getFrenchConjugations:@"mange" context:@"il a" maxResults:8];
    XCTAssertEqualObjects(avoirForms.firstObject, @"mangé");

    NSArray *negatedAuxForms = [self.engine getFrenchConjugations:@"mange" context:@"il n'a pas" maxResults:8];
    XCTAssertEqualObjects(negatedAuxForms.firstObject, @"mangé");

    NSArray *plainForms = [self.engine getFrenchConjugations:@"all" context:@"je" maxResults:8];
    XCTAssertEqualObjects(plainForms.firstObject, @"vais");
}

- (void)testFeminineAgreementAppliesToJeTuOnInEtreCompoundTenses {
    [preference setObject:@"feminine" forKey:@"genderAgreement"];

    NSArray *jeForms = [self.engine getFrenchConjugations:@"all" context:@"je" maxResults:8];
    XCTAssertTrue([jeForms containsObject:@"suis allée"]);
    XCTAssertFalse([jeForms containsObject:@"suis allé"]);

    NSArray *tuForms = [self.engine getFrenchConjugations:@"all" context:@"tu" maxResults:8];
    XCTAssertTrue([tuForms containsObject:@"es allée"]);

    NSArray *onForms = [self.engine getFrenchConjugations:@"all" context:@"on" maxResults:8];
    XCTAssertTrue([onForms containsObject:@"est allée"]);

    NSArray *afterAuxiliary = [self.engine getFrenchConjugations:@"all" context:@"je suis" maxResults:8];
    XCTAssertEqualObjects(afterAuxiliary.firstObject, @"allée");
}

- (void)testFeminineAgreementDoesNotAffectFixedGenderSubjectsOrAvoirOrSimpleTenses {
    [preference setObject:@"feminine" forKey:@"genderAgreement"];

    NSArray *elleForms = [self.engine getFrenchConjugations:@"all" context:@"elle" maxResults:8];
    XCTAssertTrue([elleForms containsObject:@"est allée"]);
    XCTAssertFalse([elleForms containsObject:@"est alléee"]);

    NSArray *avoirForms = [self.engine getFrenchConjugations:@"mange" context:@"je ai" maxResults:8];
    XCTAssertEqualObjects(avoirForms.firstObject, @"mangé");
    XCTAssertFalse([avoirForms containsObject:@"mangée"]);

    NSArray *presentForms = [self.engine getFrenchConjugations:@"all" context:@"je" maxResults:20];
    XCTAssertTrue([presentForms containsObject:@"vais"]);
    XCTAssertFalse([presentForms containsObject:@"vaise"]);
}

- (void)testUnspecifiedOrMasculineGenderKeepsDictionaryMasculineForm {
    NSArray *defaultForms = [self.engine getFrenchConjugations:@"all" context:@"je" maxResults:8];
    XCTAssertTrue([defaultForms containsObject:@"suis allé"]);

    [preference setObject:@"masculine" forKey:@"genderAgreement"];
    NSArray *masculineForms = [self.engine getFrenchConjugations:@"all" context:@"je" maxResults:8];
    XCTAssertTrue([masculineForms containsObject:@"suis allé"]);
}

- (void)testDirectObjectAgreementForElidedSingularPronoun {
    NSArray *forms = [self.engine getFrenchConjugations:@"voi" context:@"je l’ai" maxResults:8];
    XCTAssertEqualObjects(forms.firstObject, @"vu");
    XCTAssertEqualObjects(forms[1], @"vue");
}

- (void)testDirectObjectAgreementForPluralPronoun {
    NSArray *forms = [self.engine getFrenchConjugations:@"voi" context:@"je les ai" maxResults:8];
    XCTAssertEqualObjects(forms.firstObject, @"vus");
    XCTAssertEqualObjects(forms[1], @"vues");
}

- (void)testDirectObjectAgreementDoesNotApplyToIndirectObjectOrPlainAuxiliary {
    NSArray *indirectObjectForms = [self.engine getFrenchConjugations:@"parle" context:@"je lui ai" maxResults:8];
    XCTAssertEqualObjects(indirectObjectForms.firstObject, @"parlé");
    XCTAssertFalse([indirectObjectForms containsObject:@"parlée"]);
    XCTAssertFalse([indirectObjectForms containsObject:@"parlés"]);

    NSArray *plainForms = [self.engine getFrenchConjugations:@"mange" context:@"il a" maxResults:8];
    XCTAssertEqualObjects(plainForms.firstObject, @"mangé");
    XCTAssertFalse([plainForms containsObject:@"mangée"]);
}

- (void)testDirectObjectAgreementDoesNotApplyToEtreCompoundTenses {
    NSArray *forms = [self.engine getFrenchConjugations:@"all" context:@"je suis" maxResults:8];
    XCTAssertEqualObjects(forms.firstObject, @"allé");
}

- (void)testDirectObjectContextRanksAvoirFirst {
    NSDictionary *dualAuxiliaryForms = @{
        @"descendre" : @[ @"ai descendu", @"suis descendu" ],
        @"monter" : @[ @"ai monté", @"suis monté" ],
        @"passer" : @[ @"ai passé", @"suis passé" ],
        @"rentrer" : @[ @"ai rentré", @"suis rentré" ],
        @"retourner" : @[ @"ai retourné", @"suis retourné" ],
        @"sortir" : @[ @"ai sorti", @"suis sorti" ],
    };
    for (NSString *lemma in dualAuxiliaryForms) {
        NSArray *forms = [self.engine getFrenchConjugations:lemma context:@"je le" maxResults:40];
        NSArray *expected = dualAuxiliaryForms[lemma];
        XCTAssertLessThan([forms indexOfObject:expected[0]], [forms indexOfObject:expected[1]]);
    }

    NSArray *motionContext = [self.engine getFrenchConjugations:@"sortir" context:@"je" maxResults:40];
    XCTAssertLessThan([motionContext indexOfObject:@"suis sorti"], [motionContext indexOfObject:@"ai sorti"]);

    NSArray *reflexiveContext = [self.engine getFrenchConjugations:@"rentrer" context:@"elle se" maxResults:40];
    XCTAssertLessThan([reflexiveContext indexOfObject:@"est rentrée"], [reflexiveContext indexOfObject:@"a rentré"]);
}

- (void)testNegationPreservesSubjectRanking {
    NSArray *jeForms = [self.engine getFrenchConjugations:@"aller" context:@"je ne" maxResults:8];
    XCTAssertEqualObjects(jeForms.firstObject, @"vais");

    NSArray *nousForms = [self.engine getFrenchConjugations:@"aller" context:@"nous n’" maxResults:8];
    XCTAssertEqualObjects(nousForms.firstObject, @"allons");
}

- (void)testPronounContextRanksDualAuxiliaries {
    NSArray *directObject = [self.engine getFrenchConjugations:@"monter" context:@"elle la" maxResults:40];
    XCTAssertLessThan([directObject indexOfObject:@"a monté"], [directObject indexOfObject:@"est montée"]);

    NSArray *pluralObject = [self.engine getFrenchConjugations:@"descendre" context:@"nous les" maxResults:40];
    XCTAssertLessThan([pluralObject indexOfObject:@"avons descendu"], [pluralObject indexOfObject:@"sommes descendus"]);

    NSArray *reflexive = [self.engine getFrenchConjugations:@"sortir" context:@"ils se" maxResults:40];
    XCTAssertLessThan([reflexive indexOfObject:@"sont sortis"], [reflexive indexOfObject:@"ont sorti"]);
}

- (void)testElidedContextRanksConjugations {
    NSArray *jeForms = [self.engine getFrenchConjugations:@"aller" context:@"j’" maxResults:8];
    XCTAssertEqualObjects(jeForms.firstObject, @"vais");

    NSArray *ilForms = [self.engine getFrenchConjugations:@"venir" context:@"qu’il" maxResults:8];
    XCTAssertEqualObjects(ilForms.firstObject, @"vient");

    NSArray *ellesForms = [self.engine getFrenchConjugations:@"aller" context:@"qu’elles" maxResults:8];
    XCTAssertEqualObjects(ellesForms.firstObject, @"vont");

    NSArray *elidedObject = [self.engine getFrenchConjugations:@"sortir" context:@"je l’" maxResults:40];
    XCTAssertLessThan([elidedObject indexOfObject:@"ai sorti"], [elidedObject indexOfObject:@"suis sorti"]);
}

- (void)testElidedContextIsRecordedAndMerged {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller recordCommittedWord:@"j’"];
    XCTAssertEqualObjects([controller recentContext], @"j'");

    [controller recordCommittedWord:@"aime"];
    XCTAssertEqualObjects([controller recentContext], @"j'aime");

    [controller resetContext];
    [controller recordCommittedWord:@"je"];
    [controller recordCommittedWord:@"n’"];
    XCTAssertEqualObjects([controller recentContext], @"je n'");
}

- (void)testSubjectContextRanksConjugations {
    NSArray *nousForms = [self.engine getFrenchConjugations:@"all" context:@"nous" maxResults:8];
    XCTAssertEqualObjects(nousForms.firstObject, @"allons");

    NSArray *ellesForms = [self.engine getFrenchConjugations:@"all" context:@"elles" maxResults:8];
    XCTAssertEqualObjects(ellesForms.firstObject, @"vont");
    XCTAssertTrue([ellesForms containsObject:@"sont allées"]);
}

- (void)testSpellingCorrections {
    XCTAssertTrue([[self.engine getFrenchSpellingCorrections:@"ecloe" maxResults:8] containsObject:@"école"]);
    XCTAssertTrue([[self.engine getFrenchSpellingCorrections:@"bonjoru" maxResults:8] containsObject:@"bonjour"]);
    XCTAssertTrue([[self.engine getFrenchSpellingCorrections:@"pharamcie" maxResults:8] containsObject:@"pharmacie"]);
}

- (void)testCandidateMergeDeduplicatesEquivalentSpellings {
    NSString *decomposedAlle = [@"allé" decomposedStringWithCanonicalMapping];
    NSArray *merged = [self.engine mergeFrenchCandidateGroups:@[
        @[ @"allé", @"j’aime", @"École", @"cote", @"côte" ],
        @[ decomposedAlle, @"j'aime", @"école", @"allé" ],
    ]
                                                   maxResults:20];
    XCTAssertEqualObjects(merged, (@[ @"allé", @"j’aime", @"École", @"cote", @"côte" ]));
}

- (void)testCandidateMergePreservesSourcePriorityAndLimit {
    NSArray *merged = [self.engine mergeFrenchCandidateGroups:@[
        @[ @"vais", @"allons" ],
        @[ @"allons", @"aller", @"allée" ],
    ]
                                                   maxResults:3];
    XCTAssertEqualObjects(merged, (@[ @"vais", @"allons", @"aller" ]));
}

- (void)testFrequencyRankedWordsLeadWithoutSubjectContext {
    NSArray *candidates = [self.engine getFrenchCandidates:@"all"];
    XCTAssertLessThan([candidates indexOfObject:@"aller"], [candidates indexOfObject:@"vais"]);
    XCTAssertEqual(candidates.count, [NSSet setWithArray:candidates].count);
}

- (void)testExactCommonWordStaysFirstWithContext {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller recordCommittedWord:@"hier"];
    [controller setOriginalBuffer:@"je"];

    NSArray *candidates = [controller candidates:nil];

    XCTAssertEqualObjects(candidates.firstObject, @"je");
    XCTAssertLessThan([candidates indexOfObject:@"jeune"], [candidates indexOfObject:@"jetons"]);
    XCTAssertLessThan([candidates indexOfObject:@"jeu"], [candidates indexOfObject:@"jetons"]);
}

- (void)testContextConjugationStillLeadsForPrefix {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller recordCommittedWord:@"nous"];
    [controller setOriginalBuffer:@"all"];

    NSArray *candidates = [controller candidates:nil];

    XCTAssertEqualObjects(candidates.firstObject, @"allons");
}

- (void)testSingleLetterInputIgnoresContextConjugations {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller recordCommittedWord:@"je"];
    [controller setOriginalBuffer:@"p"];

    NSArray *candidates = [controller candidates:nil];

    XCTAssertEqualObjects(candidates.firstObject, @"pas");
}

- (void)testTwoLetterInputIgnoresContextConjugations {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller recordCommittedWord:@"je"];
    [controller setOriginalBuffer:@"mo"];

    NSArray *candidates = [controller candidates:nil];
    NSArray *withoutContext = [self.engine getFrenchCandidates:@"mo"];

    XCTAssertEqualObjects(candidates.firstObject, withoutContext.firstObject);
    XCTAssertNotEqualObjects(candidates.firstObject, @"meurs");
}

- (void)testNormalization {
    XCTAssertEqualObjects([self.engine normalizeFrenchText:@"ÉCOLE"], @"ecole");
    XCTAssertEqualObjects([self.engine normalizeFrenchText:@"J’AIME"], @"j'aime");
    XCTAssertEqualObjects([self.engine normalizeFrenchText:@"J‘AIME"], @"j'aime");
    XCTAssertEqualObjects([self.engine normalizeFrenchText:@"cœur"], @"coeur");
}

- (void)testEmptyKeyCharactersAreIgnored {
    TestInputController *controller = [[TestInputController alloc] init];
    NSEvent *event = KeyDownEvent(@"", 0);

    XCTAssertFalse([controller onKeyEvent:event client:nil]);
}

- (void)testApostropheExtendsCompositionInsteadOfCommitting {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"c"];

    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"'", 39) client:nil]);
    XCTAssertEqualObjects([controller originalBuffer], @"c’");
}

- (void)testHyphenExtendsCompositionInsteadOfCommitting {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"peut"];

    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"-", 27) client:nil]);
    XCTAssertEqualObjects([controller originalBuffer], @"peut-");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"peut-etre"].firstObject, @"peut-être");
}

- (void)testDirectlyTypedAccentedLettersExtendComposition {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller setOriginalBuffer:@"d"];

    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"é", 19) client:client]);
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"j", 38) client:client]);
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"a", 0) client:client]);
    XCTAssertEqualObjects([controller originalBuffer], @"déja");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"déja"].firstObject, @"déjà");

    // Explicit accents typed by the user (e.g. "là" on AZERTY) must beat unaccented homographs.
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"là"].firstObject, @"là");
}

- (void)testPlanASpaceAutoConvertsFrenchMatchesButPreservesUnknownAndEnglishWords {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    // Exact accent match -> converted on Space.
    [controller setOriginalBuffer:@"ecole"];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
    XCTAssertEqualObjects(client.insertedText, @"école ");

    // Accented elision -> converted on Space.
    [controller setOriginalBuffer:@"cetait"];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
    XCTAssertEqualObjects(client.insertedText, @"c’était ");

    // Unknown / English words without exact French match -> preserved literally on Space!
    for (NSString *rawWord in @[ @"yes", @"what", @"project", @"wo", @"Kubernetes" ]) {
        [controller resetContext];
        [controller setOriginalBuffer:rawWord];
        // Simulate IMKCandidates auto-highlighting candidate[0] without user navigation.
        NSArray *cands = [controller candidates:client];
        if (cands.count > 0)
            [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:cands.firstObject]];
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
        XCTAssertEqualObjects(client.insertedText, [rawWord stringByAppendingString:@" "], @"word: %@", rawWord);
    }
}

- (void)testPlanAReturnCommitsRawInputUnlessNavigated {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    // Unnavigated Return commits the first candidate without a trailing space and returns YES
    // (swallowing Return so it matches standard pinyin IME behavior without accidental newline/send).
    [controller setOriginalBuffer:@"git"];
    NSArray *cands = [controller candidates:client];
    NSString *firstGit = [[ConversionEngine stripCandidateAnnotation:cands.firstObject] copy];
    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:cands.firstObject]];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
    XCTAssertEqualObjects(client.insertedText, firstGit);
    XCTAssertEqualObjects(client.insertedText, @"git");

    // Unnavigated Return on "ecole" commits first candidate "école" without trailing space and returns YES.
    [controller setOriginalBuffer:@"ecole"];
    cands = [controller candidates:client];
    NSString *firstEcole = [[ConversionEngine stripCandidateAnnotation:cands.firstObject] copy];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
    XCTAssertEqualObjects(client.insertedText, firstEcole);
    XCTAssertEqualObjects(client.insertedText, @"école");

    // Keypad Enter (keyCode 76) also commits the first candidate without trailing space and returns YES.
    [controller setOriginalBuffer:@"ecole"];
    cands = [controller candidates:client];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 76) client:client]);
    XCTAssertEqualObjects(client.insertedText, @"école");

    // Navigated Return commits the chosen candidate without trailing space.
    [controller setOriginalBuffer:@"ecole"];
    cands = [controller candidates:client];
    [controller setHasNavigatedCandidates:YES];
    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:cands.firstObject]];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
    XCTAssertEqualObjects(client.insertedText, @"école");

    // Technical segment (e.g., code/identifier with "_") preserves raw text without trailing space and swallows Return.
    [controller resetContext];
    client.documentBuffer = [NSMutableString string];
    for (NSString *ch in @[ @"f", @"o", @"o", @"_", @"b", @"a", @"r" ]) {
        [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
    }
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
    XCTAssertEqualObjects(client.documentBuffer, @"foo_bar");
}

- (void)testEscapePassesThroughWhenIdleAndNeverDeletesDocumentSelection {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    // Idle Escape must return NO without calling insertText:@"" on the host client.
    XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"\x1B", 53) client:client]);
    XCTAssertEqual(client.insertCallCount, 0);

    // Active composition Escape cancels composition cleanly and returns YES.
    [controller setOriginalBuffer:@"ecole"];
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\x1B", 53) client:client]);
    XCTAssertEqualObjects([controller originalBuffer], @"");
    XCTAssertEqualObjects(client.markedText, @"");
    XCTAssertEqual(client.insertCallCount, 0);
}

- (void)testCandidateIndexResetsWhenCandidateListRebuilds {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"ecole"];
    [controller candidates:nil];

    [controller setCurrentCandidateIndex:5];

    [controller setOriginalBuffer:@"ecole"];
    [controller candidates:nil];

    XCTAssertEqual([controller currentCandidateIndex], 1);
}

- (void)testCandidateSelectionChangedSyncsIndexToActualSelection {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"ecole"];
    NSArray *candidates = [controller candidates:nil];
    XCTAssertGreaterThan(candidates.count, 2);

    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:candidates[2]]];

    XCTAssertEqual([controller currentCandidateIndex], 3);
}

- (void)testCandidatePreviewKeepsOriginalInsertionIndex {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"ecole"];

    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:@"é"]];

    XCTAssertEqual([controller insertionIndex], [controller originalBuffer].length);
}

- (void)testAutoHighlightedCandidateDoesNotOverwritePreeditText {
    TestInputController *controller = [[TestInputController alloc] init];
    [controller setOriginalBuffer:@"cont"];
    NSArray *candidates = [controller candidates:nil];
    XCTAssertGreaterThan(candidates.count, 0);

    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:candidates.firstObject]];
    XCTAssertEqual(controller.preeditCallCount, 0);

    [controller setHasNavigatedCandidates:YES];
    [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:candidates.firstObject]];
    XCTAssertEqualObjects(controller.lastPreeditString, candidates.firstObject);
}

- (void)testSpacedPunctuationGetsNarrowNoBreakSpaceAndSwallowsDuplicateManualSpace {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller setOriginalBuffer:@"bonjour"];

    [controller commitFrenchPunctuation:@"!" client:client];
    XCTAssertEqualObjects(client.insertedText, @"bonjour ! ");

    // An immediate manual Space press right after auto-spaced punctuation is absorbed so
    // muscle-memory typing ("bonjour! monde") never produces a double space.
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
    XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
}

- (void)testCommaGetsTrailingSpaceWhilePeriodAndURLsStayIntact {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller setOriginalBuffer:@"bonjour"];

    [controller commitFrenchPunctuation:@"," client:client];
    XCTAssertEqualObjects(client.insertedText, @"bonjour, ");

    // Filenames and domains must not get an unwanted space after "."
    [controller setOriginalBuffer:@"README"];
    [controller commitFrenchPunctuation:@"." client:client];
    XCTAssertEqualObjects(client.insertedText, @"README.");

    // URL schemes must not get French narrow non-breaking spaces around ":"
    [controller setOriginalBuffer:@"https"];
    [controller commitFrenchPunctuation:@":" client:client];
    XCTAssertEqualObjects(client.insertedText, @"https:");
}

- (void)testOtherPunctuationIsAppendedWithNoSpacing {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller setOriginalBuffer:@"exemple"];

    [controller commitFrenchPunctuation:@")" client:client];

    XCTAssertEqualObjects(client.insertedText, @"exemple)");
}

- (void)testSentenceEndingPunctuationResetsContextButNotOthers {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller recordCommittedWord:@"bonjour"];

    [controller setOriginalBuffer:@"monde"];
    [controller commitFrenchPunctuation:@"," client:client];
    XCTAssertEqualObjects([controller recentContext], @"bonjour monde");

    [controller setOriginalBuffer:@"fin"];
    [controller commitFrenchPunctuation:@"." client:client];
    XCTAssertNil([controller recentContext]);
}

- (void)testOnboardingShownOnlyOnFirstActivationAndKeyboardLayoutPreferenceApplies {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    [controller activateServer:client];
    XCTAssertEqual(controller.onboardingShownCount, 0);
    XCTAssertTrue([preference boolForKey:@"hasShownOnboarding"]);
    XCTAssertEqualObjects(client.overriddenKeyboardLayout, @"com.apple.keylayout.US");

    [preference setObject:@"french" forKey:@"keyboardLayout"];
    [controller activateServer:client];
    XCTAssertEqual(controller.onboardingShownCount, 0);
    XCTAssertEqualObjects(client.overriddenKeyboardLayout, @"com.apple.keylayout.French");

    client.overriddenKeyboardLayout = nil;
    [preference setObject:@"system" forKey:@"keyboardLayout"];
    [controller activateServer:client];
    // Switching back from "french" to "system" passes the active non-nil system layout ID
    // (avoiding nil, which triggers xpc_connection_cancel on macOS 27 IMK XPC proxies).
    XCTAssertNotNil(client.overriddenKeyboardLayout);
    XCTAssertNotEqualObjects(client.overriddenKeyboardLayout, @"com.apple.keylayout.French");

    TestInputController *freshSystemController = [[TestInputController alloc] init];
    FakeInsertClient *freshClient = [[FakeInsertClient alloc] init];
    [freshSystemController activateServer:freshClient];
    XCTAssertNil(freshClient.overriddenKeyboardLayout);
}

- (void)testLearnedSelectionRequiresRepeatedExplicitChoiceAndNormalizesSentenceCase {
    NSString *input = [NSString stringWithFormat:@"xtestinput%u", arc4random()];
    NSString *capitalizedInput = [input capitalizedString];
    NSString *capitalizedWord = [NSString stringWithFormat:@"Xtestword%u", arc4random()];
    NSString *lowercaseWord = [capitalizedWord lowercaseString];

    XCTAssertEqualObjects([self.engine getFrenchCandidates:input], @[ input ]);

    [self.engine recordWordSelection:capitalizedWord forInput:capitalizedInput];
    XCTAssertEqualObjects([self.engine getFrenchCandidates:input], @[ input ]);

    [self.engine recordWordSelection:capitalizedWord forInput:capitalizedInput];
    // Sentence-initial learning ("Xtestinput" -> "Xtestword") must yield lowercase mid-sentence
    // and capitalized at sentence start.
    XCTAssertEqualObjects([self.engine getFrenchCandidates:input].firstObject, lowercaseWord);
    XCTAssertEqualObjects([self.engine getFrenchCandidates:capitalizedInput].firstObject, capitalizedWord);
}

- (void)testPassiveSpaceCommitDoesNotPolluteLearnedSelections {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    for (int i = 0; i < 3; i++) {
        [controller setOriginalBuffer:@"ecole"];
        NSArray *cands = [controller candidates:client];
        [controller candidateSelectionChanged:[[NSAttributedString alloc] initWithString:cands.firstObject]];
        [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
    }

    // Even if user passively pressed Space 3 times on "a" -> "à", context "il" + "a" must still
    // yield "a" rather than being permanently overridden by passive word_selections counts.
    for (int i = 0; i < 3; i++) {
        [controller resetContext];
        [controller setOriginalBuffer:@"a"];
        [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
    }
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"il" autoCommitDefault:NULL].firstObject, @"a");
}

- (void)testManualSubstitutionOutranksLearnedSelection {
    NSString *input = [NSString stringWithFormat:@"xtestinput%u", arc4random()];
    NSString *learnedWord = [NSString stringWithFormat:@"xtestlearned%u", arc4random()];
    NSString *substitutionWord = [NSString stringWithFormat:@"xtestsubstitution%u", arc4random()];

    [self.engine recordWordSelection:learnedWord forInput:input];
    [self.engine recordWordSelection:learnedWord forInput:input];
    [self.engine addSubstitution:input value:substitutionWord];

    NSArray *forms = [self.engine getFrenchCandidates:input];
    XCTAssertEqualObjects(forms.firstObject, substitutionWord);
    XCTAssertTrue([forms containsObject:learnedWord]);

    [self.engine removeSubstitution:input];
}

- (void)testExplicitNavigatedPunctuationCommitRecordsLearnedSelection {
    NSString *input = [NSString stringWithFormat:@"xtestpunct%u", arc4random()];
    NSString *word = [NSString stringWithFormat:@"xtestpunctword%u", arc4random()];
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    for (int i = 0; i < 2; i++) {
        [controller setOriginalBuffer:input];
        [controller setHasNavigatedCandidates:YES];
        [controller setComposedBuffer:word];
        [controller commitFrenchPunctuation:@"," client:client];
    }

    XCTAssertEqualObjects([self.engine getFrenchCandidates:input].firstObject, word);
}

- (void)testOeAndAeLigaturesRestoreAndNeverDegrade {
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"coeur"].firstObject, @"cœur");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"soeur"].firstObject, @"sœur");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"oeuvre"].firstObject, @"œuvre");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"oeuf"].firstObject, @"œuf");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"boeuf"].firstObject, @"bœuf");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"oeil"].firstObject, @"œil");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"chefdoeuvre"].firstObject, @"chef-d’œuvre");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"etcaetera"].firstObject, @"et cætera");

    // Directly typed ligature must stay "cœur" and never degrade back to "coeur".
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cœur"].firstObject, @"cœur");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"CŒUR"].firstObject, @"CŒUR");
}

- (void)testFiniteVsParticipleDisambiguationAndCompoundReflexives {
    // Finite verb slot must beat higher-frequency "-é" past participles in french_words.
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"trouve" context:@"je" autoCommitDefault:NULL].firstObject, @"trouve");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"achete" context:@"il" autoCommitDefault:NULL].firstObject, @"achète");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"decide" context:@"je" autoCommitDefault:NULL].firstObject, @"décide");

    // Auxiliary+participle slot must beat higher-frequency "-e" finite forms and apply gender/number.
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"arrive" context:@"elle est" autoCommitDefault:NULL].firstObject, @"arrivée");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"parti" context:@"elle est" autoCommitDefault:NULL].firstObject, @"partie");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"mange" context:@"il a" autoCommitDefault:NULL].firstObject, @"mangé");

    [preference setObject:@"feminine" forKey:@"genderAgreement"];
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"alle" context:@"je suis" autoCommitDefault:NULL].firstObject, @"allée");
    [preference setObject:@"unspecified" forKey:@"genderAgreement"];

    // Fused "j'ai", clitic "m'a", and reflexive "s'est" / "se sont" participle agreement:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"mang" context:@"j'ai" autoCommitDefault:NULL].firstObject, @"mangé");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"donn" context:@"il m'a" autoCommitDefault:NULL].firstObject, @"donné");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"lev" context:@"elle s'est" autoCommitDefault:NULL].firstObject, @"levée");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"tromp" context:@"ils se sont" autoCommitDefault:NULL].firstObject, @"trompés");
}

- (void)testIrregularDirectObjectParticipleAgreement {
    NSArray *prendrePlural = [self.engine getFrenchConjugations:@"prend" context:@"je les ai" maxResults:8];
    XCTAssertEqualObjects(prendrePlural.firstObject, @"pris");
    XCTAssertEqualObjects(prendrePlural[1], @"prises");
    XCTAssertFalse([prendrePlural containsObject:@"priss"]);

    NSArray *mettrePlural = [self.engine getFrenchConjugations:@"mett" context:@"je les ai" maxResults:8];
    XCTAssertEqualObjects(mettrePlural.firstObject, @"mis");
    XCTAssertEqualObjects(mettrePlural[1], @"mises");
    XCTAssertFalse([mettrePlural containsObject:@"miss"]);

    // Also works when typing the irregular participle itself ("je les ai pris"):
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"pris" context:@"je les ai" autoCommitDefault:NULL].firstObject, @"pris");

    // "devoir" loses circumflex in feminine ("due", "dues") and masculine plural ("dus"):
    NSArray *devoirSg = [self.engine getFrenchConjugations:@"dev" context:@"je l'ai" maxResults:8];
    XCTAssertEqualObjects(devoirSg.firstObject, @"dû");
    XCTAssertEqualObjects(devoirSg[1], @"due");

    NSArray *devoirPl = [self.engine getFrenchConjugations:@"dev" context:@"je les ai" maxResults:8];
    XCTAssertEqualObjects(devoirPl.firstObject, @"dus");
    XCTAssertEqualObjects(devoirPl[1], @"dues");
}

- (void)testConditionalSubjunctiveAndRepairedConjugations {
    // Repaired Morphalou 1sg forms and added everyday verbs:
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"sort" context:@"je" maxResults:8].firstObject, @"sors");
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"compren" context:@"nous" maxResults:8].firstObject, @"comprenons");

    // Conditional mood:
    XCTAssertTrue([[self.engine getFrenchConjugations:@"voul" context:@"je" maxResults:20] containsObject:@"voudrais"]);
    XCTAssertTrue([[self.engine getFrenchConjugations:@"etre" context:@"il" maxResults:20] containsObject:@"serait"]);
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"voudr" context:@"je" autoCommitDefault:NULL].firstObject, @"voudrais");

    // Subjunctive mood promoted first after subjunctive triggers:
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"etre" context:@"il faut qu'il" maxResults:8].firstObject, @"soit");
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"fair" context:@"il faut qu'il" maxResults:8].firstObject, @"fasse");
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"avoi" context:@"bien qu'elle" maxResults:8].firstObject, @"ait");
    XCTAssertEqualObjects([self.engine getFrenchConjugations:@"all" context:@"je veux que tu" maxResults:8].firstObject, @"ailles");
}

- (void)testHAspireBogusElisionsAndExplicitAccentPrefixProtection {
    // French h aspiré words forbid elision:
    XCTAssertFalse([[self.engine getFrenchCandidates:@"lheros"] containsObject:@"l’héros"]);
    XCTAssertFalse([[self.engine getFrenchCandidates:@"lhasard"] containsObject:@"l’hasard"]);
    XCTAssertFalse([[self.engine getFrenchCandidates:@"lhonte"] containsObject:@"l’honte"]);

    // English words must not be split into ungrammatical French elisions:
    for (NSString *eng in @[ @"my", @"she", @"jest", @"june", @"sun", @"sin" ]) {
        BOOL autoCommit = NO;
        [self.engine getFrenchCandidates:eng context:nil autoCommitDefault:&autoCommit];
        XCTAssertFalse(autoCommit, @"English word '%@' must not auto-convert", eng);
    }

    // Standalone "git" must not auto-convert to archaic "gît" on Space:
    BOOL gitAuto = YES;
    [self.engine getFrenchCandidates:@"git" context:nil autoCommitDefault:&gitAuto];
    XCTAssertFalse(gitAuto);

    // English "Click on all" must not treat "on" after unknown word "click" as French subject "on":
    XCTAssertNotEqualObjects([self.engine getFrenchCandidates:@"all" context:@"click on" autoCommitDefault:NULL].firstObject, @"va");

    // AZERTY explicit accent prefixes ("ét", "mê") must not collapse back to unaccented "et", "me":
    XCTAssertNotEqualObjects([self.engine getFrenchCandidates:@"ét"].firstObject, @"et");
    XCTAssertNotEqualObjects([self.engine getFrenchCandidates:@"mê"].firstObject, @"me");
}

- (void)testInversionsOrdinalsAbbreviationsAndLearnerRescues {
    // Inversions & dynamic hyphenated imperative accenting:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"vasy"].firstObject, @"vas-y");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"estil"].firstObject, @"est-il");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"atil"].firstObject, @"a-t-il");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"puisje"].firstObject, @"puis-je");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ecoute-la"].firstObject, @"écoute-la");

    // Homophones & learner rescues:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"la" context:@"celui" autoCommitDefault:NULL].firstObject, @"là");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cote" context:@"a" autoCommitDefault:NULL].firstObject, @"côté");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cote" context:@"la" autoCommitDefault:NULL].firstObject, @"côte");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"pret" context:@"je suis" autoCommitDefault:NULL].firstObject, @"prêt");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"pres" context:@"tout" autoCommitDefault:NULL].firstObject, @"près");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"son" context:@"ils" autoCommitDefault:NULL].firstObject, @"sont");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"acceuillir"].firstObject, @"accueillir");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"language"].firstObject, @"langage");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"developement"].firstObject, @"développement");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"malgres"].firstObject, @"malgré");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"xxie"].firstObject, @"XXIe");

    // Ordinal typing right after direct digits ("1" + "ere" -> "1re ", "2" + "eme" -> "2e "):
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"1", 18) client:client]);
    [controller onKeyEvent:KeyDownEvent(@"e", 14) client:client];
    [controller onKeyEvent:KeyDownEvent(@"r", 15) client:client];
    [controller onKeyEvent:KeyDownEvent(@"e", 14) client:client];
    [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
    XCTAssertEqualObjects(client.insertedText, @"re ");

    XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"2", 19) client:client]);
    [controller onKeyEvent:KeyDownEvent(@"e", 14) client:client];
    [controller onKeyEvent:KeyDownEvent(@"m", 46) client:client];
    [controller onKeyEvent:KeyDownEvent(@"e", 14) client:client];
    [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
    XCTAssertEqualObjects(client.insertedText, @"e ");

    // Code operator protection ("a+b" must not turn "a" into "à+b"):
    [controller setOriginalBuffer:@"a"];
    [controller commitFrenchPunctuation:@"+" client:client];
    XCTAssertEqualObjects(client.insertedText, @"a+");

    // Abbreviation period ("Mme.") must not wipe sentence context:
    [controller recordCommittedWord:@"Bonjour"];
    [controller setOriginalBuffer:@"Mme"];
    [controller commitFrenchPunctuation:@"." client:client];
    XCTAssertEqualObjects(client.insertedText, @"Mme.");
    XCTAssertNotNil([controller recentContext]);
}

static void TypeWordAndSpace(TestInputController *controller, FakeInsertClient *client, NSString *word) {
    for (NSUInteger i = 0; i < word.length; i++) {
        NSString *ch = [word substringWithRange:NSMakeRange(i, 1)];
        [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
    }
    [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
}

- (void)testFrenchPhoneticSkeletonRescue {
    // Ear-spelled French words rescued via phonetic_key index:
    XCTAssertEqualObjects([self.engine frenchPhoneticKey:@"farmacie"], [self.engine frenchPhoneticKey:@"pharmacie"]);
    XCTAssertEqualObjects([self.engine frenchPhoneticKey:@"indepandant"], [self.engine frenchPhoneticKey:@"indépendant"]);
    XCTAssertEqualObjects([self.engine frenchPhoneticKey:@"aparteman"], [self.engine frenchPhoneticKey:@"appartement"]);
    XCTAssertEqualObjects([self.engine frenchPhoneticKey:@"opital"], [self.engine frenchPhoneticKey:@"hôpital"]);

    XCTAssertTrue([[self.engine getFrenchCandidates:@"farmacie"] containsObject:@"pharmacie"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"indepandant"] containsObject:@"indépendant"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"aparteman"] containsObject:@"appartement"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"opital"] containsObject:@"hôpital"]);
    XCTAssertTrue([[self.engine getFrenchCandidates:@"bojour"] containsObject:@"bonjour"]);
}

- (void)testVerbCoachInfinitiveDirectConjugationAndModalPreservation {
    // Typing the infinitive directly after a subject promotes conjugated forms in Learner Mode:
    BOOL autoCommit = NO;
    NSArray *jeVouloir = [self.engine getFrenchCandidates:@"vouloir" context:@"je" autoCommitDefault:&autoCommit];
    XCTAssertTrue(autoCommit);
    XCTAssertEqualObjects(jeVouloir.firstObject, @"veux");
    XCTAssertTrue([jeVouloir containsObject:@"voudrais"]);

    NSArray *subjFaire = [self.engine getFrenchCandidates:@"faire" context:@"il faut que tu" autoCommitDefault:&autoCommit];
    XCTAssertTrue(autoCommit);
    XCTAssertEqualObjects(subjFaire.firstObject, @"fasses");

    NSArray *nousPrendre = [self.engine getFrenchCandidates:@"prendre" context:@"nous" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(nousPrendre.firstObject, @"prenons");

    NSArray *jaiManger = [self.engine getFrenchCandidates:@"manger" context:@"j'ai" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(jaiManger.firstObject, @"mangé");

    NSArray *elleLever = [self.engine getFrenchCandidates:@"lever" context:@"elle s'est" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(elleLever.firstObject, @"levée");

    // Modal + infinitive ("je veux manger", "il va partir") MUST preserve the infinitive!
    NSArray *modalManger = [self.engine getFrenchCandidates:@"manger" context:@"je veux" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(modalManger.firstObject, @"manger");

    NSArray *prepPartir = [self.engine getFrenchCandidates:@"partir" context:@"avant de" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(prepPartir.firstObject, @"partir");

    // Turning off learnerMode disables infinitive override:
    [preference setBool:NO forKey:@"learnerMode"];
    NSArray *nativeVouloir = [self.engine getFrenchCandidates:@"vouloir" context:@"je" autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(nativeVouloir.firstObject, @"vouloir");
}

- (void)testLearnerShorthandsAndGenderAwareExpansion {
    BOOL autoCommit = NO;
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cad" context:nil autoCommitDefault:&autoCommit].firstObject, @"c’est-à-dire");
    XCTAssertTrue(autoCommit);
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"qqc" context:nil autoCommitDefault:&autoCommit].firstObject, @"quelque chose");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cdlt" context:nil autoCommitDefault:&autoCommit].firstObject, @"Cordialement,");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"bcp" context:nil autoCommitDefault:&autoCommit].firstObject, @"beaucoup");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"rdv" context:nil autoCommitDefault:&autoCommit].firstObject, @"rendez-vous");

    // "dsl" respects genderAgreement preference:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"dsl" context:nil autoCommitDefault:&autoCommit].firstObject, @"désolé");
    [preference setObject:@"feminine" forKey:@"genderAgreement"];
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"dsl" context:nil autoCommitDefault:&autoCommit].firstObject, @"désolée");
    [preference setObject:@"unspecified" forKey:@"genderAgreement"];

    // Disabling learnerMode turns off learner shorthands (Space preserves raw "cdlt "):
    [preference setBool:NO forKey:@"learnerMode"];
    NSArray *disabledShorthand = [self.engine getFrenchCandidates:@"cdlt" context:nil autoCommitDefault:&autoCommit];
    XCTAssertFalse([disabledShorthand containsObject:@"Cordialement,"]);
    XCTAssertFalse(autoCommit);
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    TypeWordAndSpace(controller, client, @"cdlt");
    XCTAssertEqualObjects(client.documentBuffer, @"cdlt ");
}

- (void)testNounGenderPrecedingArticleAutoCorrectionAndCliticSafety {
    // 1. "La " + "probleme " -> "Le problème " (preserves sentence-initial capitalization)
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"La");
        TypeWordAndSpace(controller, client, @"probleme");
        XCTAssertEqualObjects(client.documentBuffer, @"Le problème ");
        XCTAssertEqualObjects([controller recentContext], @"le problème");
    }

    // 2. "un " + "maison " -> "une maison "
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"un");
        TypeWordAndSpace(controller, client, @"maison");
        XCTAssertEqualObjects(client.documentBuffer, @"une maison ");
    }

    // 3. Prevocalic feminine possessive: "ma " + "idee " -> "mon idée "
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"ma");
        TypeWordAndSpace(controller, client, @"idee");
        XCTAssertEqualObjects(client.documentBuffer, @"mon idée ");
    }

    // 4. Prevocalic masculine demonstrative: "cette " + "arbre " -> "cet arbre "
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"cette");
        TypeWordAndSpace(controller, client, @"arbre");
        XCTAssertEqualObjects(client.documentBuffer, @"cet arbre ");
    }

    // 5. Prevocalic definite article elision: "le " + "ecole " -> "l’école "
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"le");
        TypeWordAndSpace(controller, client, @"ecole");
        XCTAssertEqualObjects(client.documentBuffer, @"l’école ");
    }

    // 6. Clitic safety: "il le montre" is subject + object clitic + verb, NOT article + noun!
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"il");
        TypeWordAndSpace(controller, client, @"le");
        TypeWordAndSpace(controller, client, @"montre");
        XCTAssertEqualObjects(client.documentBuffer, @"il le montre ");
    }

    // 7. Dual-gender homographs ("livre", "page") must never be altered:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"la");
        TypeWordAndSpace(controller, client, @"page");
        XCTAssertEqualObjects(client.documentBuffer, @"la page ");
    }
}

- (void)testPrecedingArticleCorrectionMarkedRangeAndStaleSelectionSafety {
    // 1. Real NSTextView / TextEdit article replacement:
    // Clears markedText first so insertText:replacementRange: replaces "la " -> "le problème "
    // cleanly without NSTextView clamping replacementRange to markedRange ("la le problème ").
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        client.simulateMarkedRangeInDocument = YES;
        TypeWordAndSpace(controller, client, @"la");
        XCTAssertEqualObjects(client.documentBuffer, @"la ");

        TypeWordAndSpace(controller, client, @"probleme");
        XCTAssertEqualObjects(client.documentBuffer, @"le problème ");
        XCTAssertEqual(client.markedRangeValue.location, NSNotFound);
    }

    // 2. Stale selectedRange where stringFromRange: returns nil after setMarkedText:@"":
    // Must NOT corrupt into "la le problème "; must cleanly fall back to "la problème ".
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"la");
        XCTAssertEqualObjects(client.documentBuffer, @"la ");

        NSString *word = @"probleme";
        for (NSUInteger i = 0; i < word.length; i++) {
            NSString *ch = [word substringWithRange:NSMakeRange(i, 1)];
            XCTAssertTrue([controller onKeyEvent:KeyDownEvent(ch, 0) client:client]);
        }
        // Simulate XPC stale selectedRange still reflecting cleared preedit length (3 + 8 = 11)
        client.simulatedStaleSelectedRange = NSMakeRange(11, 0);
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"la problème ");
    }

    // 3. First Return commits "la" and swallows Return (YES); second Return (empty buffer)
    //    passes through (NO) and resets context so "la" on a previous line is NOT rewritten by "probleme" on the next line.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        NSString *la = @"la";
        for (NSUInteger i = 0; i < la.length; i++) {
            NSString *ch = [la substringWithRange:NSMakeRange(i, 1)];
            XCTAssertTrue([controller onKeyEvent:KeyDownEvent(ch, 0) client:client]);
        }
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        [client.documentBuffer appendString:@"\n"];

        TypeWordAndSpace(controller, client, @"probleme");
        XCTAssertEqualObjects(client.documentBuffer, @"la\nproblème ");
    }
}

- (void)testOfflineReverseLookupAndStandaloneQuestionMarkSafety {
    // Offline English / Pinyin / Chinese lookup:
    BOOL autoCommit = NO;
    NSArray *deadline = [self.engine getFrenchCandidates:@"?deadline" context:nil autoCommitDefault:&autoCommit];
    XCTAssertTrue(autoCommit);
    XCTAssertEqualObjects(deadline.firstObject, @"date limite");

    NSArray *pinyin = [self.engine getFrenchCandidates:@"?yuyue" context:nil autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(pinyin.firstObject, @"rendez-vous");

    NSArray *chinese = [self.engine getFrenchCandidates:@"?报销" context:nil autoCommitDefault:&autoCommit];
    XCTAssertEqualObjects(chinese.firstObject, @"remboursement");

    // End-to-end typing "?deadline " inserts "date limite " cleanly without annotations:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"?deadline");
        XCTAssertEqualObjects(client.documentBuffer, @"date limite ");
    }

    // Standalone "?" followed by Space inserts "? ":
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"?", 44) client:client]);
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"? ");
    }

    // Standalone "?" followed by Return inserts "?" and returns NO so Return passes through:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"?", 44) client:client]);
        XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"?");
    }
}

- (void)testCandidateAnnotationsDisplayInUIAndStripCleanlyOnCommit {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];

    // Noun gender micro-tag & article fix hint in live candidate window (non-nil sender):
    [controller recordCommittedWord:@"la"];
    [controller setOriginalBuffer:@"probleme"];
    NSArray<NSString *> *rawCands = [controller candidates:nil];
    NSArray<NSString *> *uiCands = [controller candidates:client];
    XCTAssertEqualObjects(rawCands.firstObject, @"problème");
    XCTAssertTrue([uiCands.firstObject containsString:@"problème  · "]);
    XCTAssertTrue([uiCands.firstObject containsString:@"masc."]);

    // Selecting an annotated candidate from IMKCandidates must strip "  · ..." before inserting!
    controller = [[TestInputController alloc] init];
    client = [[FakeInsertClient alloc] init];
    [controller activateServer:client];
    [controller recordCommittedWord:@"je"];
    [controller setOriginalBuffer:@"vouloir"];
    NSArray<NSString *> *verbUICands = [controller candidates:client];
    NSString *voudraisAnnotated = nil;
    for (NSString *item in verbUICands) {
        if ([item hasPrefix:@"voudrais"]) {
            voudraisAnnotated = item;
            break;
        }
    }
    XCTAssertNotNil(voudraisAnnotated);
    XCTAssertTrue([voudraisAnnotated containsString:@"cond. (politesse)"]);

    [controller candidateSelected:[[NSAttributedString alloc] initWithString:voudraisAnnotated]];
    XCTAssertEqualObjects(client.insertedText, @"voudrais ");
}

- (void)testDatabaseHotSwapRecoveryNeverDropsCandidates {
    NSString *bundledDb = [[NSBundle mainBundle] pathForResource:@"french" ofType:@"sqlite3"]
                              ?: [[NSBundle bundleForClass:self.class] pathForResource:@"french" ofType:@"sqlite3"];
    XCTAssertNotNil(bundledDb);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                                    [NSString stringWithFormat:@"PlumeHotSwap-%u", arc4random()]];
    // Include a space in the directory path just like "~/Library/Input Methods/" to test URI encoding!
    NSString *spaceDir = [tempDir stringByAppendingPathComponent:@"Input Methods"];
    [fm createDirectoryAtPath:spaceDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *liveDbPath = [spaceDir stringByAppendingPathComponent:@"french.sqlite3"];
    NSString *stagingDbPath = [spaceDir stringByAppendingPathComponent:@"french-new.sqlite3"];
    NSString *subDbPath = [spaceDir stringByAppendingPathComponent:@"substitutions.sqlite3"];

    XCTAssertTrue([fm copyItemAtPath:bundledDb toPath:liveDbPath error:nil]);
    XCTAssertTrue([fm copyItemAtPath:bundledDb toPath:stagingDbPath error:nil]);

    ConversionEngine *isolatedEngine = [[ConversionEngine alloc] initWithFrenchDatabasePath:liveDbPath
                                                                   substitutionDatabasePath:subDbPath];
    NSArray *beforeSwap = [isolatedEngine getFrenchCandidates:@"n"];
    XCTAssertGreaterThan(beforeSwap.count, 5);
    XCTAssertTrue([beforeSwap containsObject:@"ne"]);

    // Simulate a live app update unlinking and replacing french.sqlite3 with a new inode while open!
    XCTAssertTrue([fm removeItemAtPath:liveDbPath error:nil]);
    XCTAssertTrue([fm moveItemAtPath:stagingDbPath toPath:liveDbPath error:nil]);

    NSArray *afterSwap = [isolatedEngine getFrenchCandidates:@"n"];
    XCTAssertGreaterThan(afterSwap.count, 5, @"Hot-swapping french.sqlite3 on disk must never cause SQLITE_IOERR fallback to @[@\"n\"]");
    XCTAssertTrue([afterSwap containsObject:@"ne"]);
    XCTAssertTrue([afterSwap containsObject:@"nous"]);

    [fm removeItemAtPath:tempDir error:nil];
}

- (void)testEnglishCodeCollisionsReturnSafetyAndPunctuationPolish {
    // 1. "the" stays "the " without tea context, but "du the" -> "du thé "; "let" never elides to "l’et".
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"the");
        XCTAssertEqualObjects(client.documentBuffer, @"the ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"let");
        XCTAssertEqualObjects(client.documentBuffer, @"let ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"du");
        TypeWordAndSpace(controller, client, @"the");
        XCTAssertEqualObjects(client.documentBuffer, @"du thé ");
    }

    // 2. Unnavigated Return after "la " + "probleme" commits first candidate "problème" (with full agreement "le problème") without trailing space and swallows Return.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"la");
        for (NSUInteger i = 0; i < @"probleme".length; i++) {
            NSString *ch = [@"probleme" substringWithRange:NSMakeRange(i, 1)];
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"le problème");
    }

    // 3. Offline "?deadline" + Return commits "date limite" cleanly and swallows Return.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"?", 44) client:client]);
        for (NSUInteger i = 0; i < @"deadline".length; i++) {
            NSString *ch = [@"deadline" substringWithRange:NSMakeRange(i, 1)];
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"date limite");
    }

    // 4. Shorthand "cdlt" + "," avoids double comma; "foo_bar;" avoids French NNBSP.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        for (NSUInteger i = 0; i < @"cdlt".length; i++) {
            NSString *ch = [@"cdlt" substringWithRange:NSMakeRange(i, 1)];
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        [controller onKeyEvent:KeyDownEvent(@",", 43) client:client];
        XCTAssertEqualObjects(client.documentBuffer, @"Cordialement, ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        for (NSString *ch in @[ @"f", @"o", @"o", @"_", @"b", @"a", @"r", @";" ]) {
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        XCTAssertEqualObjects(client.documentBuffer, @"foo_bar;");
    }

    // 5. "j'ai" + "manger" labels "mangé" as "participe passé", NOT "présent".
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        [controller recordCommittedWord:@"j'ai"];
        [controller setOriginalBuffer:@"manger"];
        NSArray<NSString *> *uiCands = [controller candidates:client];
        XCTAssertTrue([uiCands.firstObject containsString:@"mangé  · "]);
        XCTAssertTrue([uiCands.firstObject containsString:@"participe passé"]);
        XCTAssertFalse([uiCands.firstObject containsString:@"présent"]);
    }

    // 6. High-confidence phonetic/spelling rescue auto-commits on Space, while English & proper nouns stay literal.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"farmacie");
        XCTAssertEqualObjects(client.documentBuffer, @"pharmacie ");

        client.documentBuffer = [NSMutableString string];
        [controller resetContext];
        TypeWordAndSpace(controller, client, @"aparteman");
        XCTAssertEqualObjects(client.documentBuffer, @"appartement ");

        client.documentBuffer = [NSMutableString string];
        [controller resetContext];
        TypeWordAndSpace(controller, client, @"opital");
        XCTAssertEqualObjects(client.documentBuffer, @"hôpital ");

        for (NSString *keepWord in @[ @"project", @"branch", @"server", @"python", @"London", @"Kubernetes", @"edit", @"email", @"here" ]) {
            client.documentBuffer = [NSMutableString string];
            [controller resetContext];
            TypeWordAndSpace(controller, client, keepWord);
            XCTAssertEqualObjects(client.documentBuffer, [keepWord stringByAppendingString:@" "], @"word: %@", keepWord);
        }
    }

    // 7. Negation "pas" after auxiliaries ("je n'ai pas", "il n'a pas", "je ne suis pas"),
    //    "nous a", "N'oublie pas", and URL query "?" must never be corrupted.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"n'ai");
        TypeWordAndSpace(controller, client, @"pas");
        XCTAssertEqualObjects(client.documentBuffer, @"je n’ai pas ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"il");
        TypeWordAndSpace(controller, client, @"n'a");
        TypeWordAndSpace(controller, client, @"pas");
        XCTAssertEqualObjects(client.documentBuffer, @"il n’a pas ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"ne");
        TypeWordAndSpace(controller, client, @"suis");
        TypeWordAndSpace(controller, client, @"pas");
        XCTAssertEqualObjects(client.documentBuffer, @"je ne suis pas ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"nous");
        TypeWordAndSpace(controller, client, @"a");
        XCTAssertEqualObjects(client.documentBuffer, @"nous a ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"N'oublie");
        TypeWordAndSpace(controller, client, @"pas");
        XCTAssertEqualObjects(client.documentBuffer, @"N’oublie pas ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        NSString *url = @"http://localhost:8080/api?id=1";
        for (NSUInteger i = 0; i < url.length; i++) {
            NSString *ch = [url substringWithRange:NSMakeRange(i, 1)];
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        if (![controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]) {
            [client insertText:@" " replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
        }
        XCTAssertEqualObjects(client.documentBuffer, @"http://localhost:8080/api?id=1 ");
    }

    // 8. General rules: elided phonetic rescue, phonological article elision, predicative fem. agreement,
    //    context-aware English/French homographs, technical line mode, and closing delimiter cleanup.
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];

        // Elided phonetic rescue:
        TypeWordAndSpace(controller, client, @"l'opital");
        XCTAssertEqualObjects(client.documentBuffer, @"l’hôpital ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"l'aparteman");
        XCTAssertEqualObjects(client.documentBuffer, @"l’appartement ");

        // General phonological elision (nouns outside the 546-word table):
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"ma");
        TypeWordAndSpace(controller, client, @"amie");
        XCTAssertEqualObjects(client.documentBuffer, @"mon amie ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"le");
        TypeWordAndSpace(controller, client, @"homme");
        XCTAssertEqualObjects(client.documentBuffer, @"l’homme ");

        // Context-aware English/French homographs ("sure", "role"):
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"are");
        TypeWordAndSpace(controller, client, @"you");
        TypeWordAndSpace(controller, client, @"sure");
        XCTAssertEqualObjects(client.documentBuffer, @"are you sure ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"suis");
        TypeWordAndSpace(controller, client, @"sure");
        XCTAssertEqualObjects(client.documentBuffer, @"je suis sûre ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"le");
        TypeWordAndSpace(controller, client, @"role");
        XCTAssertEqualObjects(client.documentBuffer, @"le rôle ");

        // Predicative adjective/participle feminine agreement:
        [preference setObject:@"feminine" forKey:@"genderAgreement"];
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"suis");
        TypeWordAndSpace(controller, client, @"fatigue");
        XCTAssertEqualObjects(client.documentBuffer, @"je suis fatiguée ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"suis");
        TypeWordAndSpace(controller, client, @"content");
        XCTAssertEqualObjects(client.documentBuffer, @"je suis contente ");
        [preference setObject:@"unspecified" forKey:@"genderAgreement"];

        // Technical/code line mode:
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        NSString *code = @"if (a != b && c >= 0) { return true; }";
        for (NSUInteger i = 0; i < code.length; i++) {
            NSString *ch = [code substringWithRange:NSMakeRange(i, 1)];
            unsigned short kc = [ch isEqualToString:@" "] ? 49 : 0;
            if (![controller onKeyEvent:KeyDownEvent(ch, kc) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        XCTAssertEqualObjects(client.documentBuffer, @"if (a != b && c >= 0) { return true; }");

        // Closing delimiter removes trailing auto-space after "!": "(bonjour!)" -> "(bonjour\u202F!)"
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        NSString *paren = @"(bonjour!)";
        for (NSUInteger i = 0; i < paren.length; i++) {
            NSString *ch = [paren substringWithRange:NSMakeRange(i, 1)];
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        XCTAssertEqualObjects(client.documentBuffer, @"(bonjour\u202F!)");
    }

    // 9. English punctuation spacing, clitic "nous a" + participle, shorthand Return, & tech terms:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];

        // English sentence ending in "?" does not get French NNBSP:
        for (NSString *w in @[ @"are", @"you", @"sure", @"about", @"my", @"role" ]) {
            TypeWordAndSpace(controller, client, w);
        }
        for (NSString *ch in @[ @"h", @"e", @"r", @"e", @"?" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        if (![controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]) {
            [client.documentBuffer appendString:@" "];
        }
        XCTAssertEqualObjects(client.documentBuffer, @"are you sure about my role here? ");

        // Clitic "nous a" + participle ("il nous a donne", "N'oublie pas que nous a aide"):
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"il");
        TypeWordAndSpace(controller, client, @"nous");
        TypeWordAndSpace(controller, client, @"a");
        TypeWordAndSpace(controller, client, @"donne");
        XCTAssertEqualObjects(client.documentBuffer, @"il nous a donné ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"N'oublie");
        TypeWordAndSpace(controller, client, @"pas");
        TypeWordAndSpace(controller, client, @"que");
        TypeWordAndSpace(controller, client, @"nous");
        TypeWordAndSpace(controller, client, @"a");
        TypeWordAndSpace(controller, client, @"aide");
        XCTAssertEqualObjects(client.documentBuffer, @"N’oublie pas que nous a aidé ");

        // Shorthand "cdlt" + Return commits first candidate "Cordialement," without trailing space and swallows Return:
        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        for (NSString *ch in @[ @"c", @"d", @"l", @"t" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"Cordialement,");

        // Technical terms & code:
        for (NSString *term in @[ @"API", @"JSON", @"kubectl" ]) {
            [controller resetContext];
            client.documentBuffer = [NSMutableString string];
            TypeWordAndSpace(controller, client, term);
            XCTAssertEqualObjects(client.documentBuffer, [term stringByAppendingString:@" "]);
        }
    }
}

- (void)testConcurrentCandidateQueriesAndSubstitutionsDoNotCrash {
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t concurrent = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    NSArray<NSString *> *inputs = @[ @"ecole", @"farmacie", @"aparteman", @"indepandant", @"bonjour", @"nous all" ];
    for (int t = 0; t < 6; t++) {
        dispatch_group_async(group, concurrent, ^{
            for (int i = 0; i < 40; i++) {
                NSString *inp = inputs[(i + t) % inputs.count];
                NSArray *cands = [self.engine getFrenchCandidates:inp context:(i % 2 == 0 ? @"je " : nil) autoCommitDefault:nil];
                XCTAssertTrue(cands.count > 0);
                if (i % 10 == 0) {
                    NSString *k = [NSString stringWithFormat:@"xthreadtest%d", t];
                    [self.engine addSubstitution:k value:@"bonjour"];
                    [self.engine removeSubstitution:k];
                }
            }
        });
    }
    long waited = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
    XCTAssertEqual(waited, 0);
}

- (void)testPhase2SceneAwarenessUndoSuppressionPauseAndProfile {
    // 1. Scene detection from bundleIdentifier
    XCTAssertEqual([ConversionEngine sceneForBundleIdentifier:@"com.microsoft.VSCode"], PlumeInputSceneCode);
    XCTAssertEqual([ConversionEngine sceneForBundleIdentifier:@"com.tinyspeck.slackmacgap"], PlumeInputSceneChat);
    XCTAssertEqual([ConversionEngine sceneForBundleIdentifier:@"com.apple.mail"], PlumeInputSceneMailDocs);

    self.engine.activeScene = PlumeInputSceneCode;
    BOOL autoCode = NO;
    [self.engine getFrenchCandidates:@"aparteman" context:nil autoCommitDefault:&autoCode];
    XCTAssertFalse(autoCode);
    self.engine.activeScene = PlumeInputSceneGeneral;

    // 2. Personal Language Profile persistence
    [self.engine updateUserProfile:@{@"frenchLevel" : @"B2", @"region" : @"ch-romand", @"domain" : @"tech"}];
    NSDictionary *profile = [self.engine userProfile];
    XCTAssertEqualObjects(profile[@"frenchLevel"], @"B2");
    XCTAssertEqualObjects(profile[@"region"], @"ch-romand");
    XCTAssertEqualObjects(profile[@"domain"], @"tech");

    // 3. One-step Backspace Undo + automatic suppression after repeated revert
    ConversionEngine *shared = [ConversionEngine sharedEngine];
    [shared removeSuppressionForInput:@"farmacie"];
    {
        [preference setBool:YES forKey:@"commitWordWithSpace"];
        [preference setBool:YES forKey:@"learnerMode"];

        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TestInputController *controller = [[TestInputController alloc] init];
        [controller activateServer:client];

        // First auto-correction + immediate Backspace undo
        TypeWordAndSpace(controller, client, @"farmacie");
        XCTAssertEqualObjects(client.documentBuffer, @"pharmacie ");
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\x7f", 51) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"farmacie");

        // Second auto-correction + immediate Backspace undo -> activates Never-Correct suppression
        client.documentBuffer = [NSMutableString string];
        [controller resetContext];
        TypeWordAndSpace(controller, client, @"farmacie");
        XCTAssertEqualObjects(client.documentBuffer, @"pharmacie ");
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\x7f", 51) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"farmacie");
        XCTAssertTrue([shared isInputSuppressed:@"farmacie"]);

        // Subsequent typing keeps "farmacie" at #1 without auto-commit
        client.documentBuffer = [NSMutableString string];
        [controller resetContext];
        TypeWordAndSpace(controller, client, @"farmacie");
        XCTAssertEqualObjects(client.documentBuffer, @"farmacie ");

        // Removing suppression restores normal behavior
        [shared removeSuppressionForInput:@"farmacie"];
        XCTAssertFalse([shared isInputSuppressed:@"farmacie"]);

        // 4. Assistive Pause mode passes keystrokes through untouched
        [preference setBool:YES forKey:@"assistivePaused"];
        XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"a", 0) client:client]);
        [preference setBool:NO forKey:@"assistivePaused"];
    }
}

- (void)testPhase3SentenceGrammarAssistantAndErrorLedger {
    // Mandatory contractions
    NSDictionary *g1 = [self.engine grammarSuggestionForSentenceTokens:@[ @"je", @"vais", @"à", @"le" ]];
    XCTAssertEqualObjects(g1[@"suggestion"], @"au");

    // Subject-verb agreement
    NSDictionary *g2 = [self.engine grammarSuggestionForSentenceTokens:@[ @"il", @"ont" ]];
    XCTAssertEqualObjects(g2[@"suggestion"], @"a");

    // Infinitive after modal/preposition
    NSDictionary *g3 = [self.engine grammarSuggestionForSentenceTokens:@[ @"pour", @"parles" ]];
    XCTAssertEqualObjects(g3[@"suggestion"], @"parler");

    // Plural noun agreement
    NSDictionary *g4 = [self.engine grammarSuggestionForSentenceTokens:@[ @"les", @"chat" ]];
    XCTAssertEqualObjects(g4[@"suggestion"], @"chats");

    // Valid French returns nil
    NSArray *cleanTokens = @[ @"je", @"suis", @"content" ];
    XCTAssertNil([self.engine grammarSuggestionForSentenceTokens:cleanTokens]);

    // Privacy-first error ledger recording & CSV export
    [self.engine clearErrorLedger];
    [self.engine recordCorrectionEventForRawInput:@"aparteman" correctedWord:@"appartement" errorType:@"phonetic"];
    [self.engine recordCorrectionEventForRawInput:@"aparteman" correctedWord:@"appartement" errorType:@"phonetic"];
    NSArray<NSDictionary *> *entries = [self.engine errorLedgerEntriesWithLimit:10];
    XCTAssertEqual(entries.count, 1);
    XCTAssertEqualObjects(entries.firstObject[@"raw"], @"aparteman");
    XCTAssertEqualObjects(entries.firstObject[@"corrected"], @"appartement");
    XCTAssertEqualObjects(entries.firstObject[@"count"], @2);

    NSString *csv = [self.engine exportErrorLedgerCSV];
    XCTAssertTrue([csv containsString:@"aparteman"]);
    XCTAssertTrue([csv containsString:@"appartement"]);
}

- (void)testAuditFixesRegressionSuite {
    // 1. h-aspire nouns must NOT elide
    XCTAssertNil([self.engine articleCorrectionForInput:@"haricot" context:@"le" precedingWord:@"le" resolvedTarget:@"haricot"]);
    XCTAssertNil([self.engine articleCorrectionForInput:@"haine" context:@"la" precedingWord:@"la" resolvedTarget:@"haine"]);
    XCTAssertNil([self.engine articleCorrectionForInput:@"héros" context:@"le" precedingWord:@"le" resolvedTarget:@"héros"]);

    // 2. Multi-clitic object pronouns must NOT be rewritten as articles
    XCTAssertNil([self.engine articleCorrectionForInput:@"donne" context:@"il me le" precedingWord:@"le" resolvedTarget:@"donne"]);

    // 3. Homophone disambiguation & Code scene short keyword protection
    NSArray *ilsOn = [self.engine getFrenchCandidates:@"on" context:@"ils " autoCommitDefault:NULL];
    XCTAssertEqualObjects(ilsOn.firstObject, @"ont");
    NSArray *ilEt = [self.engine getFrenchCandidates:@"et" context:@"il " autoCommitDefault:NULL];
    XCTAssertEqualObjects(ilEt.firstObject, @"est");

    self.engine.activeScene = PlumeInputSceneCode;
    BOOL acCode = YES;
    NSArray *codeIn = [self.engine getFrenchCandidates:@"in" context:@"" autoCommitDefault:&acCode];
    XCTAssertEqualObjects(codeIn.firstObject, @"in");
    XCTAssertFalse(acCode);
    self.engine.activeScene = PlumeInputSceneGeneral;

    // 4. Grammar suggestion fixes & expansions
    NSDictionary *gFixed = [self.engine grammarSuggestionForSentenceTokens:@[ @"sans", @"cesse" ]];
    XCTAssertNil(gFixed);
    NSDictionary *gClitic = [self.engine grammarSuggestionForSentenceTokens:@[ @"je", @"viens", @"de", @"le" ]];
    XCTAssertNil(gClitic);
    NSDictionary *s1 = [self.engine grammarSuggestionForSentenceTokens:@[ @"nous", @"mange" ]];
    XCTAssertEqualObjects(s1[@"suggestion"], @"mangeons");
    NSDictionary *s2 = [self.engine grammarSuggestionForSentenceTokens:@[ @"les", @"cheval" ]];
    XCTAssertEqualObjects(s2[@"suggestion"], @"chevaux");
    NSDictionary *s3 = [self.engine grammarSuggestionForSentenceTokens:@[ @"deux", @"livre" ]];
    XCTAssertEqualObjects(s3[@"suggestion"], @"livres");
    NSDictionary *s4 = [self.engine grammarSuggestionForSentenceTokens:@[ @"elle", @"est", @"allé" ]];
    XCTAssertEqualObjects(s4[@"suggestion"], @"allée");

    // 5. Selective suppressed_target only blocks the targeted correction
    [self.engine addSuppressionForInput:@"deja" target:@"déja"];
    XCTAssertFalse([self.engine isInputSuppressed:@"deja"]);
    XCTAssertTrue([self.engine isInput:@"deja" suppressedForTarget:@"déja"]);
    XCTAssertFalse([self.engine isInput:@"deja" suppressedForTarget:@"déjà"]);
    [self.engine removeSuppressionForInput:@"deja"];

    // 6. Remove correction event on Backspace revert
    [self.engine clearErrorLedger];
    [self.engine recordCorrectionEventForRawInput:@"farmacie" correctedWord:@"pharmacie" errorType:@"phonetic_or_spelling"];
    XCTAssertEqual([self.engine errorLedgerEntriesWithLimit:10].count, 1);
    [self.engine removeCorrectionEventForRawInput:@"farmacie" correctedWord:@"pharmacie"];
    XCTAssertEqual([self.engine errorLedgerEntriesWithLimit:10].count, 0);

    // 7. Always-on 1-9 digit selection & Space picks candidate #1 (e.g. "je veu" + Space -> "je veux ", "je veu" + 2 -> "je veuille ")
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"je");
        for (NSString *ch in @[ @"v", @"e", @"u" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        [controller onKeyEvent:KeyDownEvent(@" ", 49) client:client];
        XCTAssertEqualObjects(client.documentBuffer, @"je veux ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"je");
        for (NSString *ch in @[ @"v", @"e", @"u" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        [controller onKeyEvent:KeyDownEvent(@"2", 19) client:client];
        XCTAssertEqualObjects(client.documentBuffer, @"je veuille ");

        // Typing "eus" + ArrowDown (jumps straight to #2 since #1 is pre-highlighted) + "2" selects #2 ("euskera ")
        FakeInsertClient *client2 = [[FakeInsertClient alloc] init];
        TestInputController *controller2 = [[TestInputController alloc] init];
        for (NSString *ch in @[ @"e", @"u", @"s" ]) {
            [controller2 onKeyEvent:KeyDownEvent(ch, 0) client:client2];
        }
        [controller2 onKeyEvent:KeyDownEvent(@"", 125) client:client2]; // ArrowDown
        [controller2 onKeyEvent:KeyDownEvent(@"2", 19) client:client2];
        XCTAssertEqualObjects(client2.documentBuffer, @"euskera ");
    }

    // 8. Article correction Backspace undo ("la probleme " -> "le problème " -> "la probleme")
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, @"la");
        TypeWordAndSpace(controller, client, @"probleme");
        XCTAssertEqualObjects(client.documentBuffer, @"le problème ");
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\x7f", 51) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"la probleme");
    }
}

- (void)testReentrantDeactivateDuringInsertTextPreservesContextAndGrammarPill {
    TestInputController *controller = [[TestInputController alloc] init];
    FakeInsertClient *client = [[FakeInsertClient alloc] init];
    __weak TestInputController *weakController = controller;
    __weak FakeInsertClient *weakClient = client;
    __block NSInteger reentrantCalls = 0;
    client.onBeforeInsertText = ^{
        reentrantCalls++;
        [weakController deactivateServer:weakClient];
    };
    [controller activateServer:client];

    TypeWordAndSpace(controller, client, @"je");
    TypeWordAndSpace(controller, client, @"vais");
    TypeWordAndSpace(controller, client, @"a");
    TypeWordAndSpace(controller, client, @"le");

    XCTAssertEqual(reentrantCalls, 4);
    XCTAssertEqual(client.insertCallCount, 4);
    XCTAssertEqualObjects(client.documentBuffer, @"je vais à le ");
    XCTAssertEqualObjects([controller pendingGrammarSuggestion][@"suggestion"], @"au");
    XCTAssertTrue([PlumeGrammarPillPanel sharedPill].isPillVisible);

    // Pressing Tab accepts "au" and immediately hides the pill.
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\t", 48) client:client]);
    XCTAssertEqualObjects(client.documentBuffer, @"je vais au ");
    XCTAssertEqualObjects([controller recentContext], @"je vais au");
    XCTAssertNil([controller pendingGrammarSuggestion]);
    XCTAssertFalse([PlumeGrammarPillPanel sharedPill].isPillVisible);

    // Grammar suggestion after comma (", ") also applies cleanly via Tab and updates context.
    TypeWordAndSpace(controller, client, @"et");
    TypeWordAndSpace(controller, client, @"nous");
    for (NSString *ch in @[ @"m", @"a", @"n", @"g", @"e" ]) {
        [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
    }
    [controller onKeyEvent:KeyDownEvent(@",", 43) client:client];
    XCTAssertEqualObjects(client.documentBuffer, @"je vais au et nous mange, ");
    XCTAssertEqualObjects([controller pendingGrammarSuggestion][@"suggestion"], @"mangeons");
    XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\t", 48) client:client]);
    XCTAssertEqualObjects(client.documentBuffer, @"je vais au et nous mangeons, ");
    XCTAssertEqualObjects([controller recentContext], @"au et nous mangeons");
    XCTAssertFalse([PlumeGrammarPillPanel sharedPill].isPillVisible);

    // Non-reentrant deactivateServer: still resets context normally.
    [controller deactivateServer:client];
    XCTAssertNil([controller recentContext]);
}

- (void)testEverydayFrenchAccentsEnglishSafetyAndUXPolish {
    // 1. Essential French words accepted as loanwords by macOS English spellchecker must auto-accent:
    for (NSArray<NSString *> *pair in @[
        @[ @"tres", @"très" ],
        @[ @"voila", @"voilà" ],
        @[ @"meme", @"même" ],
        @[ @"tete", @"tête" ],
        @[ @"fete", @"fête" ],
        @[ @"plait", @"plaît" ],
        @[ @"premiere", @"première" ],
        @[ @"bebe", @"bébé" ],
        @[ @"numero", @"numéro" ],
        @[ @"genial", @"génial" ],
        @[ @"memoire", @"mémoire" ],
        @[ @"slt", @"salut" ],
    ]) {
        BOOL ac = NO;
        NSArray *cands = [self.engine getFrenchCandidates:pair[0] context:nil autoCommitDefault:&ac];
        XCTAssertTrue(ac, @"%@ should auto-commit", pair[0]);
        XCTAssertEqualObjects(cands.firstObject, pair[1], @"%@ should resolve to %@", pair[0], pair[1]);
    }
    // English "this meme" keeps "meme", while French contexts restore café/téléphone/âge:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"meme" context:@"this" autoCommitDefault:NULL].firstObject, @"meme");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cafe" context:@"un bon" autoCommitDefault:NULL].firstObject, @"café");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"telephone" context:@"par" autoCommitDefault:NULL].firstObject, @"téléphone");

    // 2. Two-letter English words ("hi", "he", "be") must never be corrupted to "j’", "hé", "b":
    for (NSString *eng2 in @[ @"hi", @"he", @"be", @"ok", @"in", @"is", @"to", @"do", @"go" ]) {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, eng2);
        XCTAssertEqualObjects(client.documentBuffer, [eng2 stringByAppendingString:@" "], @"2-letter English '%@'", eng2);
    }

    // 3. Noun-subject "a" vs "à", embedded clitics ("tu peux maider"), and "ou" -> "où":
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"le chat" autoCommitDefault:NULL].firstObject, @"a");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"tout le monde" autoCommitDefault:NULL].firstObject, @"a");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"a" context:@"rien" autoCommitDefault:NULL].firstObject, @"à");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"maider" context:@"est-ce que tu peux" autoCommitDefault:NULL].firstObject, @"m’aider");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ou" context:@"je ne sais pas" autoCommitDefault:NULL].firstObject, @"où");

    // 4. Non-noun function words & accent-distinct homographs must not trigger false article fixes or "masc." tags:
    XCTAssertNil([self.engine articleCorrectionForInput:@"plus" context:@"elle est la" precedingWord:@"la" resolvedTarget:@"plus"]);
    XCTAssertNil([self.engine articleCorrectionForInput:@"moins" context:@"c'est la" precedingWord:@"la" resolvedTarget:@"moins"]);
    XCTAssertNil([self.engine articleCorrectionForInput:@"mais" context:@"la" precedingWord:@"la" resolvedTarget:@"mais"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"bonjour"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"comment"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"est"]);

    // 5. Direct digit "1" selects candidate #1 when panel is visible ("a" + "1" -> "à "), consecutive punct collapses space ("Quoi?!"),
    //    and inline emails/slashes don't disable French conversion for the rest of the sentence:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        [controller onKeyEvent:KeyDownEvent(@"a", 0) client:client];
        [controller onKeyEvent:KeyDownEvent(@"1", 18) client:client];
        XCTAssertEqualObjects(client.documentBuffer, @"à ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"a@b");
        TypeWordAndSpace(controller, client, @"tres");
        TypeWordAndSpace(controller, client, @"bien");
        XCTAssertEqualObjects(client.documentBuffer, @"a@b très bien ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        for (NSString *ch in @[ @"Q", @"u", @"o", @"i", @"?", @"!" ]) {
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        XCTAssertEqualObjects(client.documentBuffer, @"Quoi\u202F?!");
    }

    // 6. Backspace undo decrements learned word_selections so accidental choices don't stick forever:
    {
        uint32_t rnd = arc4random();
        NSMutableString *suffix = [NSMutableString string];
        for (int i = 0; i < 6; i++) {
            [suffix appendFormat:@"%c", (char)('a' + ((rnd >> (i * 4)) & 0x0F))];
        }
        NSString *raw = [@"xundolearn" stringByAppendingString:suffix];
        NSString *target = [@"xundotarget" stringByAppendingString:suffix];
        [self.engine recordWordSelection:target forInput:raw];
        [self.engine recordWordSelection:target forInput:raw];
        XCTAssertEqualObjects([self.engine getFrenchCandidates:raw].firstObject, target);

        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        TypeWordAndSpace(controller, client, raw);
        XCTAssertEqualObjects(client.documentBuffer, [target stringByAppendingString:@" "]);
        XCTAssertTrue([controller onKeyEvent:KeyDownEvent(@"\x7f", 51) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, raw);
        [self.engine removeSuppressionForInput:raw];
        XCTAssertEqualObjects([self.engine getFrenchCandidates:raw].firstObject, raw);
    }

    // 7. Code-scene single quote stays literal ASCII "'" instead of turning "'hello'" into "'hello’":
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        self.engine.activeScene = PlumeInputSceneCode;
        for (NSString *ch in @[ @"'", @"h", @"e", @"l", @"l", @"o", @"'" ]) {
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        self.engine.activeScene = PlumeInputSceneGeneral;
        XCTAssertEqualObjects(client.documentBuffer, @"'hello'");
    }

    // 8. Return right after auto-spaced punctuation trims trailing space; hidePalettes clears panels;
    //    string-only IMKCommandMenuItemName still updates menu preferences:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        [controller activateServer:client];
        for (NSString *ch in @[ @"b", @"o", @"n", @"j", @"o", @"u", @"r", @"!" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        XCTAssertEqualObjects(client.documentBuffer, @"bonjour\u202F! ");
        XCTAssertFalse([controller onKeyEvent:KeyDownEvent(@"\r", 36) client:client]);
        XCTAssertEqualObjects(client.documentBuffer, @"bonjour\u202F!");

        [controller setOriginalBuffer:@"ecole"];
        [controller candidates:client];
        [[PlumeCandidatePanel sharedPanel] showCandidates:@[ @"école" ] selectedIndex:0 showDigits:NO autoCommitDefault:YES forClient:client];
        XCTAssertTrue([PlumeCandidatePanel sharedPanel].isPanelVisible);
        [controller hidePalettes];
        XCTAssertFalse([PlumeCandidatePanel sharedPanel].isPanelVisible);

        NSString *savedLayout = [preference stringForKey:@"keyboardLayout"];
        @try {
            [controller performSelector:@selector(selectKeyboardLayout:) withObject:@{ @"IMKCommandMenuItemName" : @"AZERTY (Français)" }];
            XCTAssertEqualObjects([preference stringForKey:@"keyboardLayout"], @"french");
        } @finally {
            if (savedLayout) {
                [preference setObject:savedLayout forKey:@"keyboardLayout"];
            } else {
                [preference removeObjectForKey:@"keyboardLayout"];
            }
        }
    }
}

- (void)testPureFrenchMenuUsesNilTargetsAndControllerDispatchesXPCMenuActions {
    InputApplicationDelegate *delegate = [[InputApplicationDelegate alloc] init];
    NSMenu *menu = [delegate menu];
    XCTAssertNotNil(menu);
    XCTAssertNotNil([menu itemWithTitle:@"Astuces de saisie"]);

    for (NSMenuItem *item in menu.itemArray) {
        if (!item.isSeparatorItem && !item.hasSubmenu) {
            XCTAssertNil(item.target, @"IMK XPC dispatch requires nil target on %@", item.title);
        }
        for (NSMenuItem *sub in item.submenu.itemArray) {
            if (!sub.isSeparatorItem) {
                XCTAssertNil(sub.target, @"IMK XPC dispatch requires nil target on submenu %@", sub.title);
            }
        }
    }

    InputController *controller = [[InputController alloc] init];
    XCTAssertTrue([controller respondsToSelector:@selector(showTipsCard:)]);
    XCTAssertTrue([controller respondsToSelector:@selector(toggleCommitWordWithSpace:)]);
    XCTAssertTrue([controller respondsToSelector:@selector(toggleLearnerMode:)]);
    XCTAssertTrue([controller respondsToSelector:@selector(toggleAssistivePaused:)]);
    XCTAssertTrue([controller respondsToSelector:@selector(selectGenderAgreement:)]);
    XCTAssertTrue([controller respondsToSelector:@selector(selectKeyboardLayout:)]);

    NSString *savedLayout = [preference stringForKey:@"keyboardLayout"];
    NSString *savedGender = [preference stringForKey:@"genderAgreement"];

    @try {
        // Simulate IMK XPC wrapper dictionary without representedObject (title-only survival).
        NSMenuItem *swissCopy = [[NSMenuItem alloc] initWithTitle:@"QWERTZ (Suisse)" action:@selector(selectKeyboardLayout:) keyEquivalent:@""];
        [controller performSelector:@selector(selectKeyboardLayout:) withObject:@{ @"IMKCommandMenuItem" : swissCopy }];
        XCTAssertEqualObjects([preference stringForKey:@"keyboardLayout"], @"swiss-french");

        NSMenuItem *femCopy = [[NSMenuItem alloc] initWithTitle:@"Féminin" action:@selector(selectGenderAgreement:) keyEquivalent:@""];
        [controller performSelector:@selector(selectGenderAgreement:) withObject:@{ @"IMKCommandMenuItem" : femCopy }];
        XCTAssertEqualObjects([preference stringForKey:@"genderAgreement"], @"feminine");

        NSMenu *refreshed = [delegate menu];
        NSMenuItem *clavier = [refreshed itemWithTitle:@"Clavier"];
        XCTAssertEqual([clavier.submenu itemWithTitle:@"QWERTZ (Suisse)"].state, NSControlStateValueOn);
        NSMenuItem *genre = [refreshed itemWithTitle:@"Genre"];
        XCTAssertEqual([genre.submenu itemWithTitle:@"Féminin"].state, NSControlStateValueOn);
    } @finally {
        if (savedLayout) {
            [preference setObject:savedLayout forKey:@"keyboardLayout"];
        } else {
            [preference removeObjectForKey:@"keyboardLayout"];
        }
        if (savedGender) {
            [preference setObject:savedGender forKey:@"genderAgreement"];
        } else {
            [preference removeObjectForKey:@"genderAgreement"];
        }
    }
}

- (void)testComprehensiveBugFixesAuditPass {
    // 1. Everyday French words accepted by macOS EN spellchecker restore accents, while English context preserves ASCII:
    for (NSArray<NSString *> *pair in @[
        @[ @"hotel", @"hôtel" ],
        @[ @"cafe", @"café" ],
        @[ @"telephone", @"téléphone" ],
        @[ @"theatre", @"théâtre" ],
        @[ @"reunion", @"réunion" ],
        @[ @"decider", @"décider" ],
        @[ @"repetition", @"répétition" ],
        @[ @"diner", @"dîner" ],
        @[ @"mere", @"mère" ],
        @[ @"tot", @"tôt" ],
        @[ @"debut", @"début" ],
        @[ @"metier", @"métier" ],
        @[ @"gout", @"goût" ],
        @[ @"gateau", @"gâteau" ],
        @[ @"chateau", @"château" ],
        @[ @"entree", @"entrée" ],
        @[ @"preparer", @"préparer" ],
        @[ @"presenter", @"présenter" ],
        @[ @"verifier", @"vérifier" ],
    ]) {
        BOOL ac = NO;
        NSArray *cands = [self.engine getFrenchCandidates:pair[0] context:nil autoCommitDefault:&ac];
        XCTAssertTrue(ac, @"%@ should auto-commit", pair[0]);
        XCTAssertEqualObjects(cands.firstObject, pair[1], @"%@ should become %@", pair[0], pair[1]);
    }
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"hotel" context:@"at the" autoCommitDefault:NULL].firstObject, @"hotel");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"email" context:@"un" autoCommitDefault:NULL].firstObject, @"email");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"an" context:@"Send me" autoCommitDefault:NULL].firstObject, @"an");

    // 2. Valid French words & inflections must NOT be hijacked to a different homophone:
    for (NSArray<NSString *> *caseRow in @[
        @[ @"valais", @"", @"Valais" ],
        @[ @"valais", @"en", @"Valais" ],
        @[ @"Marie", @"", @"Marie" ],
        @[ @"Marie", @"Bonjour", @"Marie" ],
        @[ @"collegue", @"mon", @"collègue" ],
        @[ @"gai", @"il est", @"gai" ],
        @[ @"gaie", @"elle est", @"gaie" ],
        @[ @"hait", @"il", @"hait" ],
        @[ @"mord", @"il", @"mord" ],
        @[ @"mit", @"il", @"mit" ],
        @[ @"soirs", @"tous les", @"soirs" ],
        @[ @"docteurs", @"les", @"docteurs" ],
        @[ @"pendule", @"la", @"pendule" ],
        @[ @"fer", @"", @"fer" ],
        @[ @"maire", @"", @"maire" ],
        @[ @"pur", @"", @"pur" ],
        @[ @"Li", @"", @"Li" ],
        @[ @"ci", @"", @"ci" ],
        @[ @"Dan", @"", @"Dan" ],
    ]) {
        NSString *ctx = caseRow[1].length > 0 ? caseRow[1] : nil;
        XCTAssertEqualObjects([self.engine getFrenchCandidates:caseRow[0] context:ctx autoCommitDefault:NULL].firstObject,
                              caseRow[2], @"input=%@ ctx=%@", caseRow[0], caseRow[1]);
    }

    // 3. Elision, conjugations, proper-noun n-grams, Swiss-Romand & shorthands:
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"j'achete" context:nil autoCommitDefault:NULL].firstObject, @"j’achète");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"l'achete" context:@"je" autoCommitDefault:NULL].firstObject, @"l’achète");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"jet" context:nil autoCommitDefault:NULL].firstObject, @"jet");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"plait" context:@"s'il vous" autoCommitDefault:NULL].firstObject, @"plaît");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"france" context:@"en" autoCommitDefault:NULL].firstObject, @"France");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"geneve" context:@"de" autoCommitDefault:NULL].firstObject, @"Genève");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"etats-unis" context:@"les" autoCommitDefault:NULL].firstObject, @"États-Unis");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"xxe" context:@"le" autoCommitDefault:NULL].firstObject, @"XXe");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"neuchatel" context:nil autoCommitDefault:NULL].firstObject, @"Neuchâtel");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"leman" context:@"lac" autoCommitDefault:NULL].firstObject, @"Léman");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"fribourg" context:@"à" autoCommitDefault:NULL].firstObject, @"Fribourg");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"epfl" context:nil autoCommitDefault:NULL].firstObject, @"EPFL");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"unil" context:nil autoCommitDefault:NULL].firstObject, @"UNIL");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"cff" context:nil autoCommitDefault:NULL].firstObject, @"CFF");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"octante" context:nil autoCommitDefault:NULL].firstObject, @"octante");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"mise-a-jour" context:@"une" autoCommitDefault:NULL].firstObject, @"mise-à-jour");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"Ms" context:nil autoCommitDefault:NULL].firstObject, @"Ms");
    XCTAssertEqualObjects([self.engine getFrenchCandidates:@"ms" context:@"100" autoCommitDefault:NULL].firstObject, @"ms");
    {
        BOOL acDev = NO;
        [self.engine getFrenchCandidates:@"dev" context:@"je" autoCommitDefault:&acDev];
        XCTAssertFalse(acDev);
    }

    // 4. Domains/emails/"??"/100 ms & Option+@ chord + contraction article fix + predicative noun safety:
    {
        TestInputController *controller = [[TestInputController alloc] init];
        FakeInsertClient *client = [[FakeInsertClient alloc] init];
        [controller activateServer:client];

        for (NSString *ch in @[ @"u", @"s", @"e", @"r" ]) {
            [controller onKeyEvent:KeyDownEvent(ch, 0) client:client];
        }
        // Option+@ chord via handleEvent:client: must keep pre-AT "ecole" unaccented and stay technical through .fr
        NSEvent *optAt = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                          location:NSZeroPoint
                                     modifierFlags:NSEventModifierFlagOption
                                         timestamp:0
                                      windowNumber:0
                                           context:nil
                                        characters:@"@"
                       charactersIgnoringModifiers:@"@"
                                         isARepeat:NO
                                           keyCode:19];
        XCTAssertTrue([controller handleEvent:optAt client:client]);
        TypeWordAndSpace(controller, client, @"ecole.fr");
        XCTAssertEqualObjects(client.documentBuffer, @"user@ecole.fr ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        for (NSString *ch in @[ @"?", @"?" ]) {
            if (![controller onKeyEvent:KeyDownEvent(ch, 0) client:client]) {
                [client insertText:ch replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
            }
        }
        if (![controller onKeyEvent:KeyDownEvent(@" ", 49) client:client]) {
            [client insertText:@" " replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
        }
        XCTAssertEqualObjects(client.documentBuffer, @"?? ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        TypeWordAndSpace(controller, client, @"de");
        TypeWordAndSpace(controller, client, @"la");
        TypeWordAndSpace(controller, client, @"probleme");
        XCTAssertEqualObjects(client.documentBuffer, @"du problème ");

        [controller resetContext];
        client.documentBuffer = [NSMutableString string];
        [preference setObject:@"feminine" forKey:@"genderAgreement"];
        TypeWordAndSpace(controller, client, @"je");
        TypeWordAndSpace(controller, client, @"suis");
        TypeWordAndSpace(controller, client, @"medecin");
        [preference setObject:@"unspecified" forKey:@"genderAgreement"];
        XCTAssertEqualObjects(client.documentBuffer, @"je suis médecin ");
    }

    // 5. No polluted gender labels & fixed grammar suggestions:
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"grand"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"fatigue" surfaceWord:@"fatigué"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"ensemble"]);
    XCTAssertNil([self.engine genderLabelForNormalizedWord:@"collegue" surfaceWord:@"collègue"]);

    XCTAssertNil([self.engine articleCorrectionForInput:@"force" context:@"ca le" precedingWord:@"le" resolvedTarget:@"force"]);
    XCTAssertNil([self.engine articleCorrectionForInput:@"savoir" context:@"je veux la" precedingWord:@"la" resolvedTarget:@"savoir"]);

    NSDictionary *gALe = [self.engine grammarSuggestionForSentenceTokens:@[ @"il", @"a", @"le" ]];
    XCTAssertNil(gALe);
    NSDictionary *gTrain = [self.engine grammarSuggestionForSentenceTokens:@[ @"en", @"train", @"de", @"le" ]];
    XCTAssertNil(gTrain);
    NSDictionary *siIl = [self.engine grammarSuggestionForSentenceTokens:@[ @"Si", @"il" ]];
    XCTAssertEqualObjects(siIl[@"suggestion"], @"S’il");
    NSDictionary *ilNousA = [self.engine grammarSuggestionForSentenceTokens:@[ @"il", @"nous", @"a" ]];
    XCTAssertNil(ilNousA);
    NSDictionary *elleAlle = [self.engine grammarSuggestionForSentenceTokens:@[ @"elle", @"est", @"alle" ]];
    XCTAssertEqualObjects(elleAlle[@"suggestion"], @"allée");
    NSDictionary *pourAide = [self.engine grammarSuggestionForSentenceTokens:@[ @"pour", @"aide" ]];
    XCTAssertNil(pourAide);
    NSDictionary *marieLes = [self.engine grammarSuggestionForSentenceTokens:@[ @"Marie", @"les", @"porte" ]];
    XCTAssertNil(marieLes);
    NSDictionary *desBleu = [self.engine grammarSuggestionForSentenceTokens:@[ @"des", @"bleu" ]];
    XCTAssertEqualObjects(desBleu[@"suggestion"], @"bleus");
    NSDictionary *desPneu = [self.engine grammarSuggestionForSentenceTokens:@[ @"des", @"pneu" ]];
    XCTAssertEqualObjects(desPneu[@"suggestion"], @"pneus");

    // 7. Mandatory first-run setup gate blocks conversion until hasCompletedInitialSetup is YES:
    {
        [preference setBool:NO forKey:@"hasCompletedInitialSetup"];
        TestInputController *gated = [[TestInputController alloc] init];
        FakeInsertClient *gatedClient = [[FakeInsertClient alloc] init];
        [gated activateServer:gatedClient];
        XCTAssertFalse([gated handleEvent:KeyDownEvent(@"e", 14) client:gatedClient]);
        XCTAssertFalse([gated onKeyEvent:KeyDownEvent(@"e", 14) client:gatedClient]);
        XCTAssertEqualObjects(gatedClient.documentBuffer, @"");

        [preference setBool:YES forKey:@"hasCompletedInitialSetup"];
        TypeWordAndSpace(gated, gatedClient, @"ecole");
        XCTAssertEqualObjects(gatedClient.documentBuffer, @"école ");
    }

    // 8. Subject-matched verb filtering removes wrong-person conjugations from candidate list:
    {
        NSArray *jeVeu = [self.engine getFrenchCandidates:@"veu" context:@"je" autoCommitDefault:NULL];
        XCTAssertEqualObjects(jeVeu.firstObject, @"veux");
        XCTAssertTrue([jeVeu containsObject:@"veuille"]);
        XCTAssertFalse([jeVeu containsObject:@"veut"]);
        XCTAssertFalse([jeVeu containsObject:@"veulent"]);
        XCTAssertFalse([jeVeu containsObject:@"veuilles"]);
        XCTAssertFalse([jeVeu containsObject:@"veuillent"]);
        XCTAssertFalse([jeVeu containsObject:@"veuillez"]);

        NSArray *ilVeu = [self.engine getFrenchCandidates:@"veu" context:@"il" autoCommitDefault:NULL];
        XCTAssertEqualObjects(ilVeu.firstObject, @"veut");
        XCTAssertFalse([ilVeu containsObject:@"veux"]);
        XCTAssertFalse([ilVeu containsObject:@"veulent"]);
        XCTAssertFalse([ilVeu containsObject:@"veuillez"]);

        NSArray *vousVeu = [self.engine getFrenchCandidates:@"veu" context:@"vous" autoCommitDefault:NULL];
        XCTAssertTrue([vousVeu containsObject:@"veuillez"]);
        XCTAssertFalse([vousVeu containsObject:@"veux"]);
        XCTAssertFalse([vousVeu containsObject:@"veut"]);

        NSArray *nousVoul = [self.engine getFrenchCandidates:@"voul" context:@"nous" autoCommitDefault:NULL];
        XCTAssertTrue([nousVoul containsObject:@"voulons"]);
        XCTAssertFalse([nousVoul containsObject:@"voulait"]);
        XCTAssertFalse([nousVoul containsObject:@"voulez"]);
        XCTAssertFalse([nousVoul containsObject:@"voulaient"]);

        // Universal subject-verb agreement across core, regular, -ger/-cer, prefixed, 2-letter, nominal & wrong-person verbs:
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"all" context:@"il" autoCommitDefault:NULL].firstObject, @"va");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"parl" context:@"je" autoCommitDefault:NULL].firstObject, @"parle");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"fai" context:@"vous" autoCommitDefault:NULL].firstObject, @"faites");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"pou" context:@"je" autoCommitDefault:NULL].firstObject, @"peux");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"dev" context:@"je" autoCommitDefault:NULL].firstObject, @"dois");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"dev" context:@"ils" autoCommitDefault:NULL].firstObject, @"doivent");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"sav" context:@"je" autoCommitDefault:NULL].firstObject, @"sais");
        XCTAssertFalse([[self.engine getFrenchCandidates:@"sav" context:@"je" autoCommitDefault:NULL] containsObject:@"savez-vous"]);
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"fin" context:@"nous" autoCommitDefault:NULL].firstObject, @"finissons");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"met" context:@"il" autoCommitDefault:NULL].firstObject, @"met");
        XCTAssertFalse([[[self.engine getFrenchCandidates:@"met" context:@"il" autoCommitDefault:NULL] subarrayWithRange:NSMakeRange(0, 6)] containsObject:@"mets"]);
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"echang" context:@"nous" autoCommitDefault:NULL].firstObject, @"échangeons");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"denonc" context:@"nous" autoCommitDefault:NULL].firstObject, @"dénonçons");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"reprend" context:@"elle" autoCommitDefault:NULL].firstObject, @"reprend");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"va" context:@"je" autoCommitDefault:NULL].firstObject, @"vais");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"va" context:@"tu" autoCommitDefault:NULL].firstObject, @"vas");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"parl" context:@"Marie" autoCommitDefault:NULL].firstObject, @"parle");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"mang" context:@"les enfants" autoCommitDefault:NULL].firstObject, @"mangent");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"voul" context:@"mon ami" autoCommitDefault:NULL].firstObject, @"veut");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"parles" context:@"je" autoCommitDefault:NULL].firstObject, @"parle");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"veut" context:@"je" autoCommitDefault:NULL].firstObject, @"veux");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"veux" context:@"il" autoCommitDefault:NULL].firstObject, @"veut");
        // Object clitics ("je vous ...", "il nous ...", "s'il vous ...") must conjugate for the TRUE subject:
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"parl" context:@"je vous" autoCommitDefault:NULL].firstObject, @"parle");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"donn" context:@"il nous" autoCommitDefault:NULL].firstObject, @"donne");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"aid" context:@"tu nous" autoCommitDefault:NULL].firstObject, @"aides");
        XCTAssertEqualObjects([self.engine getFrenchCandidates:@"plait" context:@"s'il vous" autoCommitDefault:NULL].firstObject, @"plaît");
    }

    // 6. IMK UX safety: Shift+Tab does not accept grammar pill, out-of-order deactivate/activate hides panels,
    //    and ArrowDown while 1-item panel is hidden commits & clears markedText safely:
    {
        TestInputController *ctrlA = [[TestInputController alloc] init];
        TestInputController *ctrlB = [[TestInputController alloc] init];
        FakeInsertClient *clientA = [[FakeInsertClient alloc] init];
        FakeInsertClient *clientB = [[FakeInsertClient alloc] init];
        [ctrlA activateServer:clientA];
        TypeWordAndSpace(ctrlA, clientA, @"il");
        TypeWordAndSpace(ctrlA, clientA, @"ont");
        XCTAssertNotNil([ctrlA pendingGrammarSuggestion]);

        NSEvent *shiftTab = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                             location:NSZeroPoint
                                        modifierFlags:NSEventModifierFlagShift
                                            timestamp:0
                                         windowNumber:0
                                              context:nil
                                           characters:@"\x19"
                          charactersIgnoringModifiers:@"\t"
                                            isARepeat:NO
                                              keyCode:48];
        XCTAssertFalse([ctrlA handleEvent:shiftTab client:clientA]);
        XCTAssertNil([ctrlA pendingGrammarSuggestion]);

        [ctrlB activateServer:clientB];
        [ctrlA deactivateServer:clientA];

        TypeWordAndSpace(ctrlB, clientB, @"aujourdhui");
        clientB.documentBuffer = [NSMutableString string];
        [ctrlB resetContext];
        for (NSString *ch in @[ @"a", @"u", @"j", @"o", @"u", @"r", @"d", @"h", @"u", @"i" ]) {
            [ctrlB onKeyEvent:KeyDownEvent(ch, 0) client:clientB];
        }
        [ctrlB onKeyEvent:KeyDownEvent(@" ", 49) client:clientB];
        XCTAssertEqualObjects(clientB.documentBuffer, @"aujourd’hui ");
    }
}

@end
