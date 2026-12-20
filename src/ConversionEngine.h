#import "FMDB.h"
#import <Cocoa/Cocoa.h>

extern NSString *const PlumeCandidateAnnotationSeparator;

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
- (void)resetLearnedSelections;

@property NSDictionary *substitutions;

@end
