#import "InputApplicationDelegate.h"
#import "InputController.h"

extern NSUserDefaults *preference;

static NSString *const kCommitWordWithSpaceKey = @"commitWordWithSpace";
static NSString *const kGenderAgreementKey = @"genderAgreement";
static NSString *const kKeyboardLayoutKey = @"keyboardLayout";
static NSString *const kLearnerModeKey = @"learnerMode";
static NSString *const kAssistivePausedKey = @"assistivePaused";
static NSString *const kLearnerModeMenuTitle = @"Mode d’aide (Apprenant)";
static NSString *const kAssistivePausedMenuTitle = @"Mettre l’assistance en pause";
static NSString *const kTipsMenuTitle = @"Astuces de saisie";

static NSArray<NSArray<NSString *> *> *PlumeKeyboardLayoutEntries(void) {
    return @[
        @[ @"system", @"Clavier du système" ],
        @[ @"us", @"QWERTY (US)" ],
        @[ @"french", @"AZERTY (Français)" ],
        @[ @"french-pc", @"AZERTY (Français – PC)" ],
        @[ @"swiss-french", @"QWERTZ (Suisse)" ],
        @[ @"canadian-french", @"QWERTY (Canada)" ],
    ];
}

static NSString *ExtractMenuTitleFromSender(id sender) {
    if ([sender isKindOfClass:[NSMenuItem class]]) {
        return [(NSMenuItem *)sender title];
    }
    if ([sender isKindOfClass:[NSString class]]) {
        return (NSString *)sender;
    }
    if ([sender isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)sender;
        id item = dict[@"IMKCommandMenuItem"] ?: dict[@"IMKCommandMenuItemName"];
        if ([item isKindOfClass:[NSMenuItem class]]) {
            return [(NSMenuItem *)item title];
        }
        if ([item isKindOfClass:[NSString class]]) {
            return (NSString *)item;
        }
        for (id val in dict.allValues) {
            if ([val isKindOfClass:[NSMenuItem class]]) {
                return [(NSMenuItem *)val title];
            }
        }
        for (id val in dict.allValues) {
            if ([val isKindOfClass:[NSString class]] && [val length] > 0) {
                return (NSString *)val;
            }
        }
    }
    return nil;
}

@implementation InputApplicationDelegate {
    NSMenuItem *_commitWordWithSpaceItem;
    NSMenuItem *_learnerModeItem;
    NSMenuItem *_assistivePausedItem;
    NSMenuItem *_tipsItem;
    NSMenuItem *_genderUnspecifiedItem;
    NSMenuItem *_genderMasculineItem;
    NSMenuItem *_genderFeminineItem;
    NSDictionary<NSString *, NSMenuItem *> *_keyboardLayoutItems;
}

- (NSMenu *)menu {
    [self ensureMenuConfigured];
    [self syncMenuItemStates];
    return _menu;
}

- (void)ensureMenuConfigured {
    if (!_menu) {
        _menu = [[NSMenu alloc] initWithTitle:@"Menu"];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"Préférences…" action:nil keyEquivalent:@""]];
        [_menu addItem:[NSMenuItem separatorItem]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"Valider le mot avec Espace" action:nil keyEquivalent:@""]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:kLearnerModeMenuTitle action:nil keyEquivalent:@""]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:kAssistivePausedMenuTitle action:nil keyEquivalent:@""]];

        NSMenu *genreSubmenu = [[NSMenu alloc] initWithTitle:@"Genre"];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Non précisé" action:nil keyEquivalent:@""]];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Masculin" action:nil keyEquivalent:@""]];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Féminin" action:nil keyEquivalent:@""]];
        NSMenuItem *genreItem = [[NSMenuItem alloc] initWithTitle:@"Genre" action:nil keyEquivalent:@""];
        genreItem.submenu = genreSubmenu;
        [_menu addItem:genreItem];

        [_menu addItem:[NSMenuItem separatorItem]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:kTipsMenuTitle action:nil keyEquivalent:@""]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"À propos" action:nil keyEquivalent:@""]];
    }
    [self configureMenuItems];
}

- (void)awakeFromNib {
    [self configureMenuItems];
}

- (void)configureMenuItems {
    if (!_menu || _keyboardLayoutItems != nil)
        return;

    NSMenuItem *preferenceMenuItem = [_menu itemWithTitle:@"Préférences…"] ?: [_menu itemWithTitle:@"Préférences"];
    if (preferenceMenuItem) {
        preferenceMenuItem.title = @"Préférences…";
    }
    NSMenuItem *aboutMenuItem = [_menu itemWithTitle:@"À propos"];

    if (preferenceMenuItem) {
        preferenceMenuItem.target = nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
        preferenceMenuItem.action = @selector(showIMEPreferences:);
#pragma clang diagnostic pop
    }

    if (aboutMenuItem) {
        aboutMenuItem.target = nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
        aboutMenuItem.action = @selector(clickAbout:);
#pragma clang diagnostic pop
    }

    _commitWordWithSpaceItem = [_menu itemWithTitle:@"Valider le mot avec Espace"];
    _commitWordWithSpaceItem.target = nil;
    _commitWordWithSpaceItem.action = @selector(toggleCommitWordWithSpace:);

    _learnerModeItem = [_menu itemWithTitle:kLearnerModeMenuTitle];
    if (!_learnerModeItem) {
        _learnerModeItem = [[NSMenuItem alloc] initWithTitle:kLearnerModeMenuTitle action:nil keyEquivalent:@""];
        NSInteger insertIndex = _commitWordWithSpaceItem ? ([_menu indexOfItem:_commitWordWithSpaceItem] + 1) : 2;
        [_menu insertItem:_learnerModeItem atIndex:MIN(MAX(0, insertIndex), _menu.numberOfItems)];
    }
    _learnerModeItem.target = nil;
    _learnerModeItem.action = @selector(toggleLearnerMode:);

    _assistivePausedItem = [_menu itemWithTitle:kAssistivePausedMenuTitle];
    if (!_assistivePausedItem) {
        _assistivePausedItem = [[NSMenuItem alloc] initWithTitle:kAssistivePausedMenuTitle action:nil keyEquivalent:@""];
        NSInteger insertIndex = _learnerModeItem ? ([_menu indexOfItem:_learnerModeItem] + 1) : 3;
        [_menu insertItem:_assistivePausedItem atIndex:MIN(MAX(0, insertIndex), _menu.numberOfItems)];
    }
    _assistivePausedItem.target = nil;
    _assistivePausedItem.action = @selector(toggleAssistivePaused:);

    _tipsItem = [_menu itemWithTitle:kTipsMenuTitle];
    if (!_tipsItem) {
        _tipsItem = [[NSMenuItem alloc] initWithTitle:kTipsMenuTitle action:nil keyEquivalent:@""];
        NSInteger insertIndex = aboutMenuItem ? [_menu indexOfItem:aboutMenuItem] : _menu.numberOfItems;
        [_menu insertItem:_tipsItem atIndex:MIN(MAX(0, insertIndex), _menu.numberOfItems)];
    }
    _tipsItem.target = nil;
    _tipsItem.action = @selector(showTipsCard:);

    NSMenuItem *genreParentItem = [_menu itemWithTitle:@"Genre"];
    NSMenu *genreSubmenu = genreParentItem.submenu;
    _genderUnspecifiedItem = [genreSubmenu itemWithTitle:@"Non précisé"];
    _genderMasculineItem = [genreSubmenu itemWithTitle:@"Masculin"];
    _genderFeminineItem = [genreSubmenu itemWithTitle:@"Féminin"];
    for (NSMenuItem *item in @[ _genderUnspecifiedItem, _genderMasculineItem, _genderFeminineItem ]) {
        item.target = nil;
        item.action = @selector(selectGenderAgreement:);
    }

    if (![_menu itemWithTitle:@"Clavier"]) {
        NSMenu *layoutSubmenu = [[NSMenu alloc] initWithTitle:@"Clavier"];
        NSMutableDictionary<NSString *, NSMenuItem *> *itemsByCode = [NSMutableDictionary dictionary];
        for (NSArray<NSString *> *entry in PlumeKeyboardLayoutEntries()) {
            NSString *code = entry[0];
            NSString *title = entry[1];
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(selectKeyboardLayout:) keyEquivalent:@""];
            item.target = nil;
            item.representedObject = code;
            [layoutSubmenu addItem:item];
            itemsByCode[code] = item;
        }
        _keyboardLayoutItems = [itemsByCode copy];

        NSMenuItem *layoutParentItem = [[NSMenuItem alloc] initWithTitle:@"Clavier" action:nil keyEquivalent:@""];
        layoutParentItem.submenu = layoutSubmenu;
        NSInteger insertIndex = genreParentItem ? ([_menu indexOfItem:genreParentItem] + 1) : (_menu.numberOfItems - 1);
        [_menu insertItem:layoutParentItem atIndex:MAX(0, insertIndex)];
    }

    _menu.delegate = self;
    [self syncMenuItemStates];
}

- (void)syncMenuItemStates {
    if (!_menu)
        return;

    _commitWordWithSpaceItem.state = [preference boolForKey:kCommitWordWithSpaceKey] ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL learnerEnabled = [preference objectForKey:kLearnerModeKey] ? [preference boolForKey:kLearnerModeKey] : YES;
    _learnerModeItem.state = learnerEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL paused = [preference boolForKey:kAssistivePausedKey];
    _assistivePausedItem.state = paused ? NSControlStateValueOn : NSControlStateValueOff;

    NSString *gender = [preference stringForKey:kGenderAgreementKey] ?: @"unspecified";
    _genderUnspecifiedItem.state = [gender isEqualToString:@"unspecified"] ? NSControlStateValueOn : NSControlStateValueOff;
    _genderMasculineItem.state = [gender isEqualToString:@"masculine"] ? NSControlStateValueOn : NSControlStateValueOff;
    _genderFeminineItem.state = [gender isEqualToString:@"feminine"] ? NSControlStateValueOn : NSControlStateValueOff;

    NSString *layout = [preference stringForKey:kKeyboardLayoutKey] ?: @"system";
    for (NSString *code in _keyboardLayoutItems) {
        _keyboardLayoutItems[code].state = [code isEqualToString:layout] ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu != _menu)
        return;
    [self syncMenuItemStates];
}

- (void)toggleCommitWordWithSpace:(id)sender {
    [preference setBool:![preference boolForKey:kCommitWordWithSpaceKey] forKey:kCommitWordWithSpaceKey];
    [self syncMenuItemStates];
}

- (void)toggleLearnerMode:(id)sender {
    BOOL current = [preference objectForKey:kLearnerModeKey] ? [preference boolForKey:kLearnerModeKey] : YES;
    [preference setBool:!current forKey:kLearnerModeKey];
    [self syncMenuItemStates];
}

- (void)toggleAssistivePaused:(id)sender {
    BOOL nextPaused = ![preference boolForKey:kAssistivePausedKey];
    [preference setBool:nextPaused forKey:kAssistivePausedKey];
    [self syncMenuItemStates];
    if (nextPaused) {
        InputController *active = [InputController activeController];
        if (active) {
            [active commitComposition:nil];
            [active hidePalettes];
        }
    }
}

- (void)showTipsCard:(id)sender {
    [InputController showOnboardingTips];
}

- (void)selectGenderAgreement:(id)sender {
    NSString *title = ExtractMenuTitleFromSender(sender);
    if (title.length == 0)
        return;
    NSDictionary *genderByTitle = @{
        @"Non précisé" : @"unspecified",
        @"Masculin" : @"masculine",
        @"Féminin" : @"feminine",
    };
    NSString *gender = genderByTitle[title];
    if (gender) {
        [preference setObject:gender forKey:kGenderAgreementKey];
        [self syncMenuItemStates];
    }
}

- (void)selectKeyboardLayout:(id)sender {
    NSMenuItem *item = [sender isKindOfClass:[NSMenuItem class]]
        ? (NSMenuItem *)sender
        : ([sender isKindOfClass:[NSDictionary class]] && [((NSDictionary *)sender)[@"IMKCommandMenuItem"] isKindOfClass:[NSMenuItem class]]
               ? (NSMenuItem *)((NSDictionary *)sender)[@"IMKCommandMenuItem"]
               : nil);
    NSString *code = [item.representedObject isKindOfClass:[NSString class]] ? item.representedObject : nil;
    NSString *title = ExtractMenuTitleFromSender(sender);
    if (code.length == 0 && title.length > 0) {
        for (NSArray<NSString *> *entry in PlumeKeyboardLayoutEntries()) {
            if ([entry[1] isEqualToString:title]) {
                code = entry[0];
                break;
            }
        }
    }
    if ([code isKindOfClass:[NSString class]] && code.length > 0) {
        [preference setObject:code forKey:kKeyboardLayoutKey];
        [self syncMenuItemStates];
        [[NSNotificationCenter defaultCenter] postNotificationName:PlumeKeyboardLayoutDidChangeNotification object:nil];
    }
}

@end
