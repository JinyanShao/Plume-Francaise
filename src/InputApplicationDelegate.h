#import <Cocoa/Cocoa.h>

@interface InputApplicationDelegate : NSObject <NSMenuDelegate, NSApplicationDelegate> {
    IBOutlet NSMenu *_menu;
    IBOutlet NSMenuItem *_aboutMenuItem;
}
@property(NS_NONATOMIC_IOSONLY, readonly, copy) NSMenu *menu;

- (void)ensureMenuConfigured;
- (void)toggleCommitWordWithSpace:(id)sender;
- (void)toggleLearnerMode:(id)sender;
- (void)toggleAssistivePaused:(id)sender;
- (void)showTipsCard:(id)sender;
- (void)selectGenderAgreement:(id)sender;
- (void)selectKeyboardLayout:(id)sender;

@end
