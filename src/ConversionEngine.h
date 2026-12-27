#import "FMDB.h"
#import <Cocoa/Cocoa.h>

extern NSString *const PlumeCandidateAnnotationSeparator;

typedef NS_ENUM(NSInteger, PlumeInputScene) {
    PlumeInputSceneGeneral = 0,
    PlumeInputSceneCode = 1,
    PlumeInputSceneChat = 2,
    PlumeInputSceneMailDocs = 3,
    PlumeInputSceneLearning = 4,
};

@interface ConversionEngine : NSObject

+ (instancetype)sharedEngine;
+ (NSString *)stripCandidateAnnotation:(NSString *)candidateString;

- (instancetype)initWithFrenchDatabasePath:(NSString *)frenchDbPath
                  substitutionDatabasePath:(NSString *)subDbPath;

- (NSArray *)getFrenchCandidates:(NSString *)originalInput;
- (NSArray *)getFrenchCandidates:(NSString *)originalInput
                         context:(NSString *)context
               autoCommitDefault:(BOOL *)autoCommitDefault;
- (NSArray<NSString *> *)annotatedDisplayCandidatesForCandidates:(NSArray<NSString *> *)candidates
                                                   originalInput:(NSString *)originalInput
                                                         context:(NSString *)context;

- (NSDictionary *)articleCorrectionForInput:(NSString *)originalInput
                                    context:(NSString *)context
                              precedingWord:(NSString *)precedingWord
                             resolvedTarget:(NSString *)resolvedTarget;
- (NSArray<NSDictionary *> *)lookupFrenchForReverseQuery:(NSString *)query maxResults:(NSInteger)max;
- (NSString *)frenchPhoneticKey:(NSString *)text;
- (NSString *)genderLabelForNormalizedWord:(NSString *)normalizedWord;
- (BOOL)shouldUseFrenchTypographicSpacingForWord:(NSString *)word context:(NSString *)context;
- (NSString *)shorthandExpansionForInput:(NSString *)input;

- (NSArray *)getFrenchConjugations:(NSString *)input maxResults:(NSInteger)max;
- (NSArray *)getFrenchConjugations:(NSString *)input context:(NSString *)context maxResults:(NSInteger)max;
- (NSArray *)getFrenchSpellingCorrections:(NSString *)input maxResults:(NSInteger)max;
- (NSArray *)predictFrenchWordsForContext:(NSString *)context prefixFilter:(NSString *)prefix maxResults:(NSInteger)max;
- (NSArray *)mergeFrenchCandidateGroups:(NSArray *)groups maxResults:(NSInteger)max;
- (NSString *)normalizeFrenchText:(NSString *)text;

- (NSDictionary *)allSubstitutions;
- (void)addSubstitution:(NSString *)key value:(NSString *)value;
- (void)removeSubstitution:(NSString *)key;

- (void)recordWordSelection:(NSString *)word forInput:(NSString *)input;
- (void)decrementWordSelection:(NSString *)word forInput:(NSString *)input;
- (void)resetLearnedSelections;

- (NSString *)genderLabelForNormalizedWord:(NSString *)normalizedWord;
- (NSString *)genderLabelForNormalizedWord:(NSString *)normalizedWord surfaceWord:(NSString *)surfaceWord;
- (NSArray<NSString *> *)annotatedDisplayCandidatesForCandidates:(NSArray<NSString *> *)candidates
                                                   originalInput:(NSString *)originalInput
                                                         context:(NSString *)context;

// Phase 2: Scene awareness, User Control (Suppression), and Personal Language Profile
+ (PlumeInputScene)sceneForBundleIdentifier:(NSString *)bundleIdentifier;
- (NSArray<NSDictionary *> *)allSuppressionRules;
- (void)addSuppressionForInput:(NSString *)rawInput target:(NSString *)target;
- (void)removeSuppressionForInput:(NSString *)rawInput;
- (BOOL)isInputSuppressed:(NSString *)rawInput;
- (BOOL)isInput:(NSString *)rawInput suppressedForTarget:(NSString *)target;
- (BOOL)recordAutoCorrectionRevertForInput:(NSString *)rawInput committedTarget:(NSString *)target;

- (NSDictionary<NSString *, NSString *> *)userProfile;
- (void)updateUserProfile:(NSDictionary<NSString *, NSString *> *)updates;

// Phase 3: Sentence-Level Grammar Assistant & Privacy-First Error Ledger (Wordcloud)
- (NSDictionary<NSString *, NSString *> *)grammarSuggestionForSentenceTokens:(NSArray<NSString *> *)tokens;
- (void)recordCorrectionEventForRawInput:(NSString *)rawInput
                           correctedWord:(NSString *)correctedWord
                               errorType:(NSString *)errorType;
- (void)removeCorrectionEventForRawInput:(NSString *)rawInput
                           correctedWord:(NSString *)correctedWord;
- (NSArray<NSDictionary *> *)errorLedgerEntriesWithLimit:(NSInteger)limit;
- (void)clearErrorLedger;
- (NSString *)exportErrorLedgerCSV;

@property (atomic, assign) PlumeInputScene activeScene;
@property NSDictionary *substitutions;

@end
