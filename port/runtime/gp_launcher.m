/* App launcher: finds the player's game folder, sets the game up on first launch (or after the game or the converter
   changed), then hands the cache to the runtime. The converter is a Python tool shipped in the app's Resources; it uses the
   LLVM tools and Python bundled in the app's converter/toolchain.

   One window goes through these states by itself: searching -> setup -> ready. The player only has to act when the game is
   not found (drop or choose the folder) and to press Play. The window's structure, colors and event loop are adapted from
   the launcher of the Singularity Mac port. */
#import "gp_launcher.h"
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dirent.h>
#include <fcntl.h>
#include <libproc.h>
#include <signal.h>
#include <unistd.h>
#include "gp.h"
#include "gp_window.h"
#include "gp_enhance.h"
#include "gp_gamepad.h"

#define APP_NAME @"FEAR Native"
#define DEFAULTS_KEY @"GameFolder"
#define HINT @"More graphics options are in the game: Options > Performance > Advanced video card options > Mac. Connect a controller before you press Play."
#define SETUP_FREE_BYTES (2ll << 30)       /* free space the setup asks for */

static NSString *support_dir(void)
{
    NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *dir = [dirs.firstObject stringByAppendingPathComponent:APP_NAME];
    NSError *err = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err])
        gp_fatal("cannot create %s: %s", dir.UTF8String, err.localizedDescription.UTF8String);
    return dir;
}
static NSString *cache_dir(void) { return [support_dir() stringByAppendingPathComponent:@"cache"]; }
static NSString *converter_dir(void) { return [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"converter"]; }

static _Noreturn void alert_and_exit(NSString *title, NSString *text)
{
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text;
    a.alertStyle = NSAlertStyleCritical;
    [a runModal];
    exit(1);
}

/* ------------------------------------------------------------ checking a game folder */
static bool is_file(NSString *path)
{
    BOOL dir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] && !dir;
}
static bool is_dir(NSString *path)
{
    BOOL dir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] && dir;
}
static bool has_game(NSString *dir) { return is_file([dir stringByAppendingPathComponent:@"FEAR.exe"]); }

/* Adds the folders that hold FEAR.exe, at most depth levels below the roots, nearest first. It reads up to limit folders
   and stops at the deadline, so a full disk does not hold the player up. */
static void scan(NSArray<NSString *> *roots, int depth, int limit, CFTimeInterval deadline, NSMutableArray<NSString *> *found)
{
    NSMutableArray<NSString *> *level = [roots mutableCopy];
    for (int d = 0; d <= depth && level.count; d++) {
        NSMutableArray<NSString *> *next = [NSMutableArray array];
        for (NSString *dir in level) {
            if (--limit < 0 || CACurrentMediaTime() > deadline) return;
            DIR *h = opendir(dir.fileSystemRepresentation);
            if (!h) continue;
            NSMutableArray<NSString *> *subs = [NSMutableArray array];
            bool game = false;
            for (struct dirent *e; (e = readdir(h)); ) {
                if (e->d_name[0] == '.') continue;
                if (!strcasecmp(e->d_name, "FEAR.exe")) game = true;
                if (e->d_type != DT_DIR && e->d_type != DT_LNK && e->d_type != DT_UNKNOWN) continue;
                NSString *name = [NSString stringWithUTF8String:e->d_name];
                if (name && ![@[@"app", @"photoslibrary", @"musiclibrary", @"framework"] containsObject:name.pathExtension.lowercaseString] &&
                    ![name isEqualToString:@"node_modules"]) [subs addObject:[dir stringByAppendingPathComponent:name]];
            }
            closedir(h);
            if (game && has_game(dir)) { if (![found containsObject:dir]) [found addObject:dir]; }
            else [next addObjectsFromArray:subs];
        }
        level = next;
    }
}

/* what the player chose or dropped -> the game folder: FEAR.exe itself, an expansion folder inside the game, or a folder
   around the game all work */
static NSString *game_folder_from(NSString *path)
{
    if (!is_dir(path)) path = path.stringByDeletingLastPathComponent;
    if (!has_game(path) && has_game(path.stringByDeletingLastPathComponent)) return path.stringByDeletingLastPathComponent;
    NSMutableArray *found = [NSMutableArray array];
    scan(@[path], 4, 3000, CACurrentMediaTime() + 2, found);
    return found.firstObject;
}

static NSTask *python_task(NSString *script, NSArray *args, id out)
{
    NSString *converter = converter_dir();
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:[converter stringByAppendingPathComponent:@"toolchain/python/bin/python3"]];
    t.arguments = [@[@"-B", [converter stringByAppendingPathComponent:script]] arrayByAddingObjectsFromArray:args];
    t.standardOutput = out; t.standardError = out;
    t.currentDirectoryURL = [NSURL fileURLWithPath:converter];
    /* Python's cache files would break the seal of the app's signature; a player's own Python settings do not apply */
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    for (NSString *key in env.allKeys) if ([key hasPrefix:@"PYTHON"]) [env removeObjectForKey:key];
    env[@"PYTHONDONTWRITEBYTECODE"] = @"1";
    env[@"PYTHONPATH"] = [converter stringByAppendingPathComponent:@"weapon-libs"];
    t.environment = env;
    return t;
}
static NSTask *converter_task(NSArray *args, id out) { return python_task(@"tools/convert.py", args, out); }
/* why a folder with FEAR.exe cannot be used, in the player's words; nil when it can. Every version of the game is accepted
   whose files can be converted (tools/gamecheck.py); *tested tells whether it is the one the port is tested with. */
static NSString *folder_problem(NSString *dir, bool *tested)
{
    int fd = open([dir stringByAppendingPathComponent:@"FEAR.exe"].fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return @"FEAR.exe can't be read. If macOS asked for access to the folder, allow it in System Settings > Privacy & Security > Files & Folders.";
    close(fd);
    NSPipe *out = [NSPipe pipe];
    NSTask *t = converter_task(@[@"--inspect", dir], out);
    if (![t launchAndReturnError:nil]) return @"This app is damaged. Download it again.";
    NSData *data = [out.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    NSString *answer = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (tested) *tested = [answer isEqualToString:@"OK tested"];
    if (t.terminationStatus == 0 && [answer hasPrefix:@"OK "]) return nil;
    if ([answer hasPrefix:@"NO "]) return [answer substringFromIndex:3];
    return @"The game files can't be read. Copy or install the game again.";
}

/* ------------------------------------------------------------ finding the game
   Spotlight finds FEAR.exe anywhere it is indexed. The usual places are looked through as well; those that make macOS ask
   the player for access come last. Returns the first folder that works, or the first one that does not and its problem. */
static NSString *find_game(NSString **problem)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = NSHomeDirectory(), *support = [home stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *(^in_home)(NSString *) = ^(NSString *p) { return [home stringByAppendingPathComponent:p]; };
    __block NSString *bad = nil, *bad_problem = nil;
    NSMutableSet *seen = [NSMutableSet set];
    NSString *(^pick)(NSArray *) = ^NSString *(NSArray *dirs) {
        for (NSString *dir in dirs) {
            if ([seen containsObject:dir] || [dir containsString:@"/.Trash/"]) continue;
            [seen addObject:dir];
            if (!has_game(dir)) continue;
            NSString *p = folder_problem(dir, NULL);
            if (!p) return dir;
            if (!bad) { bad = dir; bad_problem = p; }
        }
        return nil;
    };
    NSString *(^look)(NSArray *, int) = ^NSString *(NSArray *roots, int depth) {
        NSMutableArray *found = [NSMutableArray array];
        scan(roots, depth, 30000, CACurrentMediaTime() + 10, found);
        return pick(found);
    };
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:DEFAULTS_KEY], *dir;
    if (saved && (dir = pick(@[saved]))) return dir;

    NSMutableArray *spot = [NSMutableArray array];
    NSPipe *out = [NSPipe pipe];
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/mdfind"];
    t.arguments = @[@"-name", @"FEAR.exe"];
    t.standardOutput = out; t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if ([t launchAndReturnError:nil]) {
        /* with Spotlight switched off a query can take minutes */
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ if (t.isRunning) [t terminate]; });
        NSData *data = [out.fileHandleForReading readDataToEndOfFile];
        [t waitUntilExit];
        for (NSString *line in [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"])
            if (line.length) [spot addObject:line.stringByDeletingLastPathComponent];
    }
    if ((dir = pick(spot))) return dir;

    NSMutableArray *roots = [@[in_home(@"Games"), in_home(@"GOG Games"), in_home(@"Applications"), @"/Applications", @"/Users/Shared",
                               [support stringByAppendingPathComponent:@"Steam/steamapps/common"]] mutableCopy];
    NSMutableArray *drives = [@[in_home(@".wine/drive_c")] mutableCopy];                /* Windows drives of CrossOver and Wine */
    NSString *bottles = [support stringByAppendingPathComponent:@"CrossOver/Bottles"];
    for (NSString *b in [fm contentsOfDirectoryAtPath:bottles error:nil])
        [drives addObject:[[bottles stringByAppendingPathComponent:b] stringByAppendingPathComponent:@"drive_c"]];
    for (NSString *d in drives)
        for (NSString *sub in @[@"GOG Games", @"Program Files (x86)", @"Program Files", @"Games"]) [roots addObject:[d stringByAppendingPathComponent:sub]];
    if ((dir = look(roots, 3))) return dir;

    NSMutableArray *asking = [@[in_home(@"Downloads"), in_home(@"Desktop"), in_home(@"Documents")] mutableCopy];
    for (NSURL *v in [fm mountedVolumeURLsIncludingResourceValuesForKeys:@[NSURLVolumeIsLocalKey] options:NSVolumeEnumerationSkipHiddenVolumes]) {
        NSNumber *local = nil;
        if (![v.path isEqualToString:@"/"] && [v getResourceValue:&local forKey:NSURLVolumeIsLocalKey error:nil] && local.boolValue) [asking addObject:v.path];
    }
    if ((dir = look(asking, 5))) return dir;
    *problem = bad ? [NSString stringWithFormat:@"Found a copy in “%@”, but it can't be used. %@", bad.lastPathComponent, bad_problem] : nil;
    return nil;
}

/* ------------------------------------------------------------ the converter */
static bool cache_is_valid(NSString *game)
{
    if (!is_file([cache_dir() stringByAppendingPathComponent:@"manifest.json"])) return false;
    NSTask *t = converter_task(@[@"--check", game, cache_dir()], NSFileHandle.fileHandleWithNullDevice);
    if (![t launchAndReturnError:nil]) return false;           /* the setup that follows reports why */
    [t waitUntilExit];
    return t.terminationStatus == 0;
}
/* The new weapons, gloves and sleeves (port/blender) are made on the player's Mac, because they take their colors and movements
   from the game. They lie beside the cache, which a new conversion empties. */
static NSString *weapons_path(void) { return [support_dir() stringByAppendingPathComponent:@"Models/FEARMacModels.Arch00"]; }
static bool weapons_are_made(NSString *game)
{
    if (!is_file(weapons_path())) return false;
    NSTask *t = python_task(@"blender/pack.py", @[game, weapons_path()], NSFileHandle.fileHandleWithNullDevice);
    if (![t launchAndReturnError:nil]) return false;
    [t waitUntilExit];
    return t.terminationStatus == 0;
}
/* the converter runs compilers of its own; all of them stop together */
static void stop_tree(pid_t pid)
{
    pid_t kids[256];
    int n = proc_listchildpids(pid, kids, sizeof kids);
    kill(pid, SIGTERM);
    for (int i = 0; i < n && i < 256; i++) if (kids[i] > 0) stop_tree(kids[i]);
}

/* ------------------------------------------------------------ settings
   The resolution is the game's own setting: it lives in the game's settings.cfg in the user folder, which is edited
   here. The Mac graphics options are in the game's menu (gp_enhance.h). */
static NSString *settings_cfg_path(void)
{
    return [NSString stringWithFormat:@"%s/Shared Documents/Monolith Productions/FEAR/settings.cfg", gp_user_root()];
}
static void write_resolution(int w, int h)
{
    NSString *path = settings_cfg_path();
    NSString *dir = path.stringByDeletingLastPathComponent;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *l in [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"])
        if (l.length && ![l hasPrefix:@"\"ScreenWidth\""] && ![l hasPrefix:@"\"ScreenHeight\""] && ![l hasPrefix:@"\"BitDepth\""]) [lines addObject:l];
    [lines addObject:@"\"BitDepth\" \"32\""];
    [lines addObject:[NSString stringWithFormat:@"\"ScreenWidth\" \"%d\"", w]];
    [lines addObject:[NSString stringWithFormat:@"\"ScreenHeight\" \"%d\"", h]];
    NSError *err = nil;
    if (![[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err])
        alert_and_exit(@"Cannot save the settings", err.localizedDescription);
}
static void current_resolution(int *w, int *h)
{
    *w = 1920; *h = 1080;
    for (NSString *l in [[NSString stringWithContentsOfFile:settings_cfg_path() encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"]) {
        NSArray *p = [l componentsSeparatedByString:@"\""];               // "Key" "Value"
        if (p.count >= 4 && [p[1] isEqualToString:@"ScreenWidth"]) *w = [p[3] intValue];
        if (p.count >= 4 && [p[1] isEqualToString:@"ScreenHeight"]) *h = [p[3] intValue];
    }
}

/* ------------------------------------------------------------ window */
#define WIN_W 880.0
#define WIN_H 780.0
#define PANEL_W 380.0
#define PAD 22.0
#define TEXT_W (PANEL_W - 2 * PAD)

static NSColor *rgb(unsigned hex, double alpha)
{
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:alpha];
}
#define C_GROUND 0x05090Au
#define C_PANEL  0x0A1212u
#define C_LINE   0x7FB5ABu
#define C_TEXT   0xEAF1EFu
#define C_HINT   0x9DB2ADu
#define C_RED    0xC21A1Au       /* the red of the game's "paused" */
#define C_RED_BAR 0xE03A30u
#define C_WARN   0xF0B44Au

static NSTextField *text(NSString *s, CGFloat size, NSFontWeight weight, unsigned color)
{
    NSTextField *t = [NSTextField wrappingLabelWithString:s];
    t.font = [NSFont systemFontOfSize:size weight:weight];
    t.textColor = rgb(color, 1);
    t.selectable = NO;
    t.preferredMaxLayoutWidth = TEXT_W;
    return t;
}
static NSTextField *heading(NSString *s, CGFloat size, unsigned color)
{
    NSFont *f = [NSFont fontWithName:@"DINCondensed-Bold" size:size] ?: [NSFont systemFontOfSize:size * 0.8 weight:NSFontWeightHeavy];
    return [NSTextField labelWithAttributedString:[[NSAttributedString alloc] initWithString:s.uppercaseString
        attributes:@{ NSFontAttributeName: f, NSForegroundColorAttributeName: rgb(color, 1), NSKernAttributeName: @(size * 0.05) }]];
}

/* a progress bar in the launcher's colors (the standard one takes the player's accent color); below 0 it moves back and forth */
@interface LauncherBar : NSView
@property (nonatomic) double value;
@end
@implementation LauncherBar { CALayer *fill; }
- (instancetype)init
{
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, TEXT_W, 6)])) return nil;
    self.wantsLayer = YES;
    self.layer.backgroundColor = rgb(C_LINE, 0.22).CGColor;
    self.layer.cornerRadius = 3;
    self.layer.masksToBounds = YES;
    fill = [CALayer layer];
    fill.backgroundColor = rgb(C_RED_BAR, 1).CGColor;
    fill.cornerRadius = 3;
    fill.anchorPoint = CGPointMake(0, 0);
    [self.layer addSublayer:fill];
    [self.widthAnchor constraintEqualToConstant:TEXT_W].active = YES;
    [self.heightAnchor constraintEqualToConstant:6].active = YES;
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityProgressIndicatorRole;
    self.value = -1;
    return self;
}
- (void)setValue:(double)value
{
    _value = value;
    [fill removeAllAnimations];
    fill.bounds = CGRectMake(0, 0, value < 0 ? TEXT_W * 0.25 : TEXT_W * MIN(value, 1), 6);
    if (value < 0) {
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.x"];
        a.fromValue = @0; a.toValue = @(TEXT_W * 0.75);
        a.duration = 1.2; a.autoreverses = YES; a.repeatCount = HUGE_VALF;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [fill addAnimation:a forKey:@"move"];
    } else self.accessibilityValue = @(value);
}
@end

/* the red button; a standard button turns gray when the window is in the background, as after a long setup */
@interface LauncherButton : NSButton
@end
@implementation LauncherButton
- (NSSize)intrinsicContentSize { NSSize s = super.intrinsicContentSize; return NSMakeSize(s.width + 28, 34); }
- (void)highlight:(BOOL)on { [super highlight:on]; self.layer.backgroundColor = rgb(on ? 0x8E1010u : C_RED, 1).CGColor; }
@end

typedef NS_ENUM(int, launcher_state) { SEARCHING, NO_GAME, SETUP, WEAPONS, FAILED, READY };

@class LauncherController;
@interface LauncherView : NSView                        /* the whole window takes a dropped game folder */
@property (weak) LauncherController *owner;
@end

@interface LauncherController : NSObject <NSWindowDelegate, NSApplicationDelegate>
@property (strong) NSWindow *window;
@property (strong) CALayer *art, *drawn, *dropFrame;
@property (strong) NSImageView *logo;
@property (strong) NSView *drawnLogo, *panel;
@property (strong) NSStackView *content;
@property (strong) LauncherBar *bar;
@property (strong) NSTextField *status;
@property (strong) NSPopUpButton *resolution, *display, *contact, *volumetric, *torch, *flash, *blur, *pbr, *textures, *sound;
@property (copy) NSString *game, *problem, *details, *weapons_problem;
@property (strong) NSTask *task, *sharpener;                /* sharpener: gp_upscale_all() */
@property (strong) NSButton *sharpen_all;
@property (strong) NSTextField *hint;
@property (strong) id<NSObject> awake;
@property launcher_state state;
@property int run;                                      /* counts searches and setups: results of an older one are ignored */
@property BOOL play, quit, untested, weapons_made;
- (void)use:(NSString *)path;
@end

@implementation LauncherView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    if (![info.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }]) return NSDragOperationNone;
    self.owner.dropFrame.hidden = NO;
    return NSDragOperationLink;
}
- (void)draggingExited:(id<NSDraggingInfo>)info { (void)info; self.owner.dropFrame.hidden = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    self.owner.dropFrame.hidden = YES;
    NSURL *u = [info.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }].firstObject;
    if (!u) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{ [self.owner use:u.path]; });
    return YES;
}
@end

static const int sizes[][2] = { {1280,720}, {1600,900}, {1920,1080}, {2560,1440}, {3840,2160} };
#define NSIZES ((int)(sizeof sizes / sizeof *sizes))

@implementation LauncherController

/* ---- building blocks */
- (NSButton *)button:(NSString *)title action:(SEL)action main:(BOOL)main
{
    NSButton *b = [main ? LauncherButton.class : NSButton.class buttonWithTitle:title target:self action:action];
    b.controlSize = NSControlSizeLarge;
    if (main) {
        b.keyEquivalent = @"\r";
        b.bordered = NO;
        b.wantsLayer = YES;
        b.layer.backgroundColor = rgb(C_RED, 1).CGColor;
        b.layer.cornerRadius = 8;
        b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.whiteColor }];
    }
    return b;
}
- (NSStackView *)row:(NSArray<NSView *> *)views
{
    NSStackView *r = [NSStackView stackViewWithViews:views];
    r.spacing = 10;
    return r;
}
/* the three steps at the top of the panel */
- (NSView *)steps
{
    static NSString *const names[] = { @"Find game", @"Set up", @"Play" };
    int at = self.state <= NO_GAME ? 0 : self.state == READY ? 2 : 1;
    NSMutableArray *v = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        NSString *symbol = i < at ? @"checkmark.circle.fill" : [NSString stringWithFormat:@"%d.circle%@", i + 1, i == at ? @".fill" : @""];
        NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:i < at ? @"Done" : @""]];
        icon.contentTintColor = i == at ? rgb(C_TEXT, 1) : rgb(C_LINE, i < at ? 1 : 0.6);
        NSStackView *step = [self row:@[icon, text(names[i], 12, i == at ? NSFontWeightSemibold : NSFontWeightRegular, i == at ? C_TEXT : C_HINT)]];
        step.spacing = 5;
        [v addObject:step];
    }
    NSStackView *r = [self row:v];
    r.spacing = 20;
    return r;
}
- (void)show:(launcher_state)state
{
    self.state = state;
    self.bar = nil; self.status = nil; self.resolution = nil; self.display = nil; self.contact = nil; self.volumetric = nil;
    NSMutableArray<NSView *> *v = [NSMutableArray arrayWithObject:[self steps]];
    NSString *title = nil;
    NSMutableArray<NSView *> *body = [NSMutableArray array];
    switch (state) {
    case SEARCHING:
        title = @"Looking for F.E.A.R.";
        self.bar = [LauncherBar new];
        [body addObject:text(@"Searching this Mac for your copy of the game. If macOS asks for access to a folder, allow it.", 13, NSFontWeightRegular, C_HINT)];
        [body addObject:self.bar];
        [body addObject:[self button:@"Choose Folder…" action:@selector(choose:) main:NO]];
        break;
    case NO_GAME:
        title = self.problem ? @"That copy won't work" : @"Where is F.E.A.R.?";
        if (self.problem) [body addObject:text(self.problem, 13, NSFontWeightMedium, C_WARN)];
        [body addObject:text(self.problem ? @"Drag another game folder onto this window, or choose it." :
                             @"Drag your F.E.A.R. game folder onto this window, or choose it. It is the folder with FEAR.exe in it.", 13, NSFontWeightRegular, C_TEXT)];
        [body addObject:[self row:@[[self button:@"Choose Folder…" action:@selector(choose:) main:YES], [self button:@"Search Again" action:@selector(search:) main:NO]]]];
        [body addObject:[self button:@"Where do I get the game folder?" action:@selector(help:) main:NO]];
        ((NSButton *)body.lastObject).bordered = NO;
        ((NSButton *)body.lastObject).contentTintColor = rgb(C_LINE, 1);
        ((NSButton *)body.lastObject).controlSize = NSControlSizeRegular;
        break;
    case SETUP:
        title = @"Setting up the game";
        self.bar = [LauncherBar new];
        self.status = text(@"Checking the game files", 13, NSFontWeightMedium, C_TEXT);
        [body addObject:self.bar];
        [body addObject:self.status];
        [body addObject:text(@"This happens once and takes several minutes. You can use your Mac in the meantime. If you quit, setup continues where it stopped.", 12, NSFontWeightRegular, C_HINT)];
        [body addObject:[self folder_row]];
        break;
    case WEAPONS:
        title = @"Making the weapons";
        self.bar = [LauncherBar new];
        self.status = text(@"Making the weapons", 13, NSFontWeightMedium, C_TEXT);
        [body addObject:self.bar];
        [body addObject:self.status];
        [body addObject:text(@"Your weapons, gloves and sleeves are made anew from your copy of the game, with far more detail. This happens once and takes 10 minutes or more. You can use your Mac in the meantime. If you quit or play now, it continues the next time you open this app.", 12, NSFontWeightRegular, C_HINT)];
        [body addObject:[self button:@"Play Now with the Old Weapons" action:@selector(skip_weapons:) main:NO]];
        [body addObject:[self folder_row]];
        break;
    case FAILED:
        title = @"Setup didn't finish";
        [body addObject:text(self.problem, 13, NSFontWeightMedium, C_WARN)];
        [body addObject:[self row:self.details.length ? @[[self button:@"Try Again" action:@selector(retry:) main:YES], [self button:@"Copy Details" action:@selector(copy_details:) main:NO]]
                                                      : @[[self button:@"Try Again" action:@selector(retry:) main:YES]]]];
        [body addObject:[self folder_row]];
        break;
    case READY: {
        title = @"Ready to play";
        self.resolution = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.resolution.accessibilityLabel = @"Resolution";
        int w, h, sel = 2;
        current_resolution(&w, &h);
        for (int i = 0; i < NSIZES; i++) {
            [self.resolution addItemWithTitle:[NSString stringWithFormat:@"%d × %d", sizes[i][0], sizes[i][1]]];
            if (sizes[i][0] == w && sizes[i][1] == h) sel = i;
        }
        [self.resolution selectItemAtIndex:sel];
        self.display = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.display.accessibilityLabel = @"Display";
        self.display.toolTip = @"Control-Command-F switches during the game.";
        [self.display addItemsWithTitles:@[@"Full Screen", @"Window"]];
        [self.display selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_WINDOW_KEY] ? 1 : 0];
        self.contact = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.contact.accessibilityLabel = @"Contact Shadows";
        self.contact.toolTip = @"Small, sharp shadows where objects touch a surface. They need Contact-Hardening Shadows (PCSS), which is on by default in the game's options.";
        [self.contact addItemsWithTitles:@[@"On", @"Off"]];
        [self.contact selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_CONTACT_KEY] ? 1 : 0];
        self.volumetric = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.volumetric.accessibilityLabel = @"Volumetric Light";
        self.volumetric.toolTip = @"Lamps and the flashlight cast visible beams, with shadows through them, and light up smoke. It needs Contact-Hardening Shadows (PCSS), which is on by default in the game's options.";
        [self.volumetric addItemsWithTitles:@[@"On", @"Off"]];
        [self.volumetric selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_VOLUMETRIC_KEY] ? 1 : 0];
        self.torch = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.torch.accessibilityLabel = @"Flashlight Shadows";
        self.torch.toolTip = @"What stands in the light of the flashlight throws long shadows. The original game has none. They need Contact-Hardening Shadows (PCSS), which is on by default in the game's options.";
        [self.torch addItemsWithTitles:@[@"On", @"Off"]];
        [self.torch selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_TORCH_KEY] ? 0 : 1];
        self.flash = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.flash.accessibilityLabel = @"Gunfire Light";
        self.flash.toolTip = @"Shots and explosions light up the whole room, and what stands in it throws moving shadows. In the original game their light reaches a few meters. It needs Contact-Hardening Shadows (PCSS), which is on by default in the game's options.";
        [self.flash addItemsWithTitles:@[@"On", @"Off"]];
        [self.flash selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_FLASH_KEY] ? 0 : 1];
        self.blur = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.blur.accessibilityLabel = @"Motion Blur";
        self.blur.toolTip = @"Moving Objects blurs only what moves by itself, along its own path: enemies, your weapon while you reload, grenades and rockets. The room stays sharp when you turn. Objects and Camera also blurs the picture when you turn.";
        [self.blur addItemsWithTitles:@[@"Off", @"Moving Objects", @"Objects and Camera"]];
        [self.blur selectItemAtIndex:gp_enh_blur_setting()];
        self.pbr = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.pbr.accessibilityLabel = @"Realistic Materials";
        self.pbr.toolTip = @"Metal, concrete, tiles and skin each catch the light in their own way (physically based rendering), and flat surfaces get fine detail. The original game looks different. The detail appears bit by bit the first time you visit a place.";
        [self.pbr addItemsWithTitles:@[@"On", @"Off"]];
        [self.pbr selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_PBR_KEY] ? 0 : 1];
        self.textures = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.textures.accessibilityLabel = @"Sharper Textures";
        self.textures.toolTip = @"Redraws the game's textures at twice their size with neural networks on your Mac. This happens while you play: the first time you visit a place, its textures get sharper within a minute or two, and then more detailed one by one, beginning with what fills most of the screen. The results are kept. Do All Now does it for the whole game in advance.";
        [self.textures addItemsWithTitles:@[@"On", @"Off"]];
        [self.textures selectItemAtIndex:[NSUserDefaults.standardUserDefaults boolForKey:@GP_TEXTURES_KEY] ? 0 : 1];
        self.sound = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self.sound.accessibilityLabel = @"3D Sound";
        self.sound.toolTip = @"Places every sound around you, muffles it behind walls, and works out the echo of the room you are in from the shape of the level (Steam Audio). Automatic asks your Mac whether you wear headphones. Off is the plain stereo of the original game.";
        [self.sound addItemsWithTitles:@[@"Automatic", @"Headphones", @"Speakers", @"Off"]];
        [self.sound selectItemAtIndex:MAX(0, MIN(3, [NSUserDefaults.standardUserDefaults integerForKey:@GP_SOUND_KEY]))];
        NSButton *play = [self button:@"Play" action:@selector(play:) main:YES];
        [play.widthAnchor constraintEqualToConstant:TEXT_W].active = YES;
        [body addObject:[self row:@[text(@"Resolution", 13, NSFontWeightRegular, C_TEXT), self.resolution]]];
        [body addObject:[self row:@[text(@"Display", 13, NSFontWeightRegular, C_TEXT), self.display]]];
        [body addObject:[self row:@[text(@"Contact Shadows", 13, NSFontWeightRegular, C_TEXT), self.contact]]];
        [body addObject:[self row:@[text(@"Volumetric Light", 13, NSFontWeightRegular, C_TEXT), self.volumetric]]];
        [body addObject:[self row:@[text(@"Flashlight Shadows", 13, NSFontWeightRegular, C_TEXT), self.torch]]];
        [body addObject:[self row:@[text(@"Gunfire Light", 13, NSFontWeightRegular, C_TEXT), self.flash]]];
        [body addObject:[self row:@[text(@"Realistic Materials", 13, NSFontWeightRegular, C_TEXT), self.pbr]]];
        self.sharpen_all = [NSButton buttonWithTitle:@"Do All Now" target:self action:@selector(sharpen:)];
        self.sharpen_all.toolTip = @"Sharpens the textures of the whole game while this window is open. It takes hours, mostly on the Neural Engine, and is faster while nobody uses the Mac. You can stop at any time and go on later; what is done is kept.";
        [body addObject:[self row:@[text(@"Sharper Textures", 13, NSFontWeightRegular, C_TEXT), self.textures, self.sharpen_all]]];
        [body addObject:[self row:@[text(@"Motion Blur", 13, NSFontWeightRegular, C_TEXT), self.blur]]];
        [body addObject:[self row:@[text(@"3D Sound", 13, NSFontWeightRegular, C_TEXT), self.sound]]];
        [body addObject:play];
        if (self.untested) [body addObject:text(@"This version of F.E.A.R. hasn't been tested with this app. If something doesn't work, please report it on GitHub.", 12, NSFontWeightRegular, C_WARN)];
        self.hint = text(self.weapons_problem ?: HINT, 12, NSFontWeightRegular, self.weapons_problem ? C_WARN : C_HINT);
        [body addObject:self.hint];
        [body addObject:[self folder_row]];
        break; }
    }
    [v addObject:heading(title, 28, C_TEXT)];
    [v addObjectsFromArray:body];
    [self.content setViews:v inGravity:NSStackViewGravityTop];
    [self.content setCustomSpacing:18 afterView:v[0]];
    for (NSView *x in v) if (x != v[0] && [x isKindOfClass:NSStackView.class] && ((NSStackView *)x).views.count > 1 && [((NSStackView *)x).views[1] isKindOfClass:NSPopUpButton.class]) [self.content setCustomSpacing:5 afterView:x];   /* the settings */
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: title });
}
- (NSView *)folder_row
{
    NSTextField *path = [NSTextField labelWithString:self.game.stringByAbbreviatingWithTildeInPath ?: @""];
    path.font = [NSFont systemFontOfSize:11];
    path.textColor = rgb(C_HINT, 1);
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.toolTip = self.game;
    path.accessibilityLabel = [@"Game folder: " stringByAppendingString:self.game ?: @""];
    [path setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *change = [NSButton buttonWithTitle:@"Change…" target:self action:@selector(choose:)];
    change.controlSize = NSControlSizeSmall;
    change.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    NSStackView *r = [self row:@[path, change]];
    [r.widthAnchor constraintLessThanOrEqualToConstant:TEXT_W].active = YES;
    return r;
}

- (void)build
{
    NSRect frame = NSMakeRect(0, 0, WIN_W, WIN_H);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    w.title = @"F.E.A.R.";
    w.titleVisibility = NSWindowTitleHidden;
    w.titlebarAppearsTransparent = YES;
    w.movableByWindowBackground = YES;
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.backgroundColor = rgb(C_GROUND, 1);
    w.releasedWhenClosed = NO;
    w.delegate = self;
    self.window = w;
    LauncherView *root = [[LauncherView alloc] initWithFrame:frame];
    root.owner = self;
    root.wantsLayer = YES;
    [root registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    w.contentView = root;

    /* the picture: 4:3 like the game's screens, moved to the right so its middle is beside the panel */
    CGRect whole = NSRectToCGRect(frame), art = CGRectMake(82, -25, 1059, 794);    /* without the light strip at the top */
    self.drawn = [CALayer layer];
    self.drawn.frame = whole;
    CGImageRef img = gp_art_drawn_background((size_t)WIN_W * 2, (size_t)WIN_H * 2);
    self.drawn.contents = (__bridge id)img;
    CGImageRelease(img);
    self.art = [CALayer layer];
    self.art.frame = art;
    self.art.opacity = 0;
    CAGradientLayer *edge = [CAGradientLayer layer];
    edge.frame = self.art.bounds;
    edge.startPoint = CGPointMake(0, 0.5); edge.endPoint = CGPointMake(1, 0.5);
    edge.colors = @[(id)NSColor.clearColor.CGColor, (id)NSColor.blackColor.CGColor];
    edge.locations = @[@0, @0.3];
    self.art.mask = edge;
    [root.layer addSublayer:self.drawn];
    [root.layer addSublayer:self.art];
    CAGradientLayer *side = [CAGradientLayer layer], *foot = [CAGradientLayer layer];
    side.frame = foot.frame = whole;
    side.startPoint = CGPointMake(0, 0.5); side.endPoint = CGPointMake(1, 0.5);
    side.colors = @[(id)rgb(C_GROUND, 1).CGColor, (id)rgb(C_GROUND, 0.95).CGColor, (id)rgb(C_GROUND, 0.0).CGColor];
    side.locations = @[@0, @0.19, @0.62];
    foot.startPoint = CGPointMake(0.5, 0); foot.endPoint = CGPointMake(0.5, 1);
    foot.colors = @[(id)rgb(C_GROUND, 0.85).CGColor, (id)rgb(C_GROUND, 0).CGColor];
    foot.locations = @[@0, @0.35];
    [root.layer addSublayer:side];
    [root.layer addSublayer:foot];
    self.dropFrame = [CALayer layer];
    self.dropFrame.frame = CGRectInset(whole, 8, 8);
    self.dropFrame.borderColor = rgb(C_LINE, 1).CGColor;
    self.dropFrame.borderWidth = 3;
    self.dropFrame.cornerRadius = 10;
    self.dropFrame.hidden = YES;
    [root.layer addSublayer:self.dropFrame];

    NSStackView *name = [NSStackView stackViewWithViews:@[heading(@"F.E.A.R.", 74, C_TEXT), heading(@"First Encounter Assault Recon", 17, C_HINT)]];
    name.orientation = NSUserInterfaceLayoutOrientationVertical;
    name.alignment = NSLayoutAttributeLeading;
    name.spacing = 0;
    name.translatesAutoresizingMaskIntoConstraints = NO;
    self.drawnLogo = name;
    self.logo = [NSImageView new];
    self.logo.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.logo.imageAlignment = NSImageAlignLeft;
    self.logo.alphaValue = 0;
    self.logo.frame = NSMakeRect(28, WIN_H - 34 - 118, 400, 118);
    self.logo.accessibilityLabel = @"F.E.A.R.";
    [self.logo unregisterDraggedTypes];

    self.panel = [NSView new];
    self.panel.wantsLayer = YES;
    self.panel.layer.backgroundColor = rgb(C_PANEL, 0.86).CGColor;
    self.panel.layer.borderColor = rgb(C_LINE, 0.35).CGColor;
    self.panel.layer.borderWidth = 1;
    self.panel.layer.cornerRadius = 10;
    self.panel.translatesAutoresizingMaskIntoConstraints = NO;
    self.content = [NSStackView new];
    self.content.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.content.alignment = NSLayoutAttributeLeading;
    self.content.spacing = 12;
    self.content.translatesAutoresizingMaskIntoConstraints = NO;
    [self.panel addSubview:self.content];
    [root addSubview:name];
    [root addSubview:self.logo];
    [root addSubview:self.panel];
    [NSLayoutConstraint activateConstraints:@[
        [name.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:34],
        [name.topAnchor constraintEqualToAnchor:root.topAnchor constant:44],
        [self.panel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:32],
        [self.panel.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-32],
        [self.panel.widthAnchor constraintEqualToConstant:PANEL_W],
        [self.content.leadingAnchor constraintEqualToAnchor:self.panel.leadingAnchor constant:PAD],
        [self.content.trailingAnchor constraintEqualToAnchor:self.panel.trailingAnchor constant:-PAD],
        [self.content.topAnchor constraintEqualToAnchor:self.panel.topAnchor constant:18],
        [self.content.bottomAnchor constraintEqualToAnchor:self.panel.bottomAnchor constant:-18],
    ]];
}

/* fade from our drawing to the game's own pictures */
- (void)show_art
{
    NSString *game = self.game;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGImageRef back = gp_art_game_background(game), logo = gp_art_game_logo(game);
        NSImage *icon = gp_art_game_icon(game);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (icon) NSApp.applicationIconImage = icon;                 /* in the Dock while the app runs */
            [CATransaction begin];
            [CATransaction setAnimationDuration:NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : 0.9];
            if (back) { self.art.contents = (__bridge id)back; self.art.opacity = 1; self.drawn.opacity = 0; }
            [CATransaction commit];
            if (logo) {
                /* the game stretches its square textures to 4:3 */
                NSSize s = NSMakeSize(CGImageGetWidth(logo) * 4.0 / 3.0, CGImageGetHeight(logo));
                self.logo.imageScaling = NSImageScaleAxesIndependently;
                self.logo.frame = NSMakeRect(24, WIN_H - 40 - 400 * s.height / s.width, 400, 400 * s.height / s.width);
                self.logo.image = [[NSImage alloc] initWithCGImage:logo size:s];
                self.logo.alphaValue = 1;
                self.drawnLogo.hidden = YES;
            }
            CGImageRelease(back);
            CGImageRelease(logo);
        });
    });
}

/* ---- the steps */
- (IBAction)search:(id)sender
{
    (void)sender;
    int run = ++self.run;
    self.problem = nil;
    [self show:SEARCHING];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = nil, *game = find_game(&problem);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (run != self.run) return;
            if (game) { [self found:game]; return; }
            self.problem = problem;
            [self show:NO_GAME];
        });
    });
}
- (void)use:(NSString *)path                            /* a folder the player chose or dropped */
{
    NSString *name = path.lastPathComponent.lowercaseString;
    if (!is_dir(path) && [name hasPrefix:@"setup_"]) {
        [self refuse:@"This is the game's installer, not the installed game. Install it first, then choose the folder it creates."];
        return;
    }
    NSString *game = game_folder_from(path);
    if (!game) { [self refuse:[NSString stringWithFormat:@"There is no FEAR.exe in “%@”.", path.lastPathComponent]]; return; }
    NSString *problem = folder_problem(game, NULL);
    if (problem) { [self refuse:problem]; return; }
    if ([game isEqualToString:self.game] && (self.state == SETUP || self.state == READY)) return;
    [self found:game];
}
/* a wrong choice does not disturb a setup or a game that is ready */
- (void)refuse:(NSString *)problem
{
    if (self.state == SETUP || self.state == READY || self.state == FAILED) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"That folder can't be used";
        a.informativeText = problem;
        [a beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    self.run++;
    self.problem = problem;
    [self show:NO_GAME];
}
- (void)found:(NSString *)game
{
    [self stop_task];
    int run = ++self.run;
    self.game = game;
    self.problem = nil;
    self.weapons_problem = nil;
    [NSUserDefaults.standardUserDefaults setObject:game forKey:DEFAULTS_KEY];
    [self show_art];
    [self show:SETUP];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        bool ready = cache_is_valid(game), tested = true, weapons = weapons_are_made(game);
        folder_problem(game, &tested);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (run != self.run) return;
            self.untested = !tested;
            self.weapons_made = weapons;
            if (ready) [self make_weapons]; else [self convert];
        });
    });
}
/* the textures of the whole game, in a process of its own: this app without the game (gp_main.c) */
- (void)stop_sharpening
{
    NSTask *t = self.sharpener;
    self.sharpener = nil;
    if (t.isRunning) { [t terminate]; [t waitUntilExit]; }
}
- (IBAction)sharpen:(id)sender
{
    (void)sender;
    if (self.sharpener) {
        [self stop_sharpening];
        self.sharpen_all.title = @"Do All Now";
        self.hint.stringValue = @"Stopped. What is done is kept, and Do All Now goes on from there.";
        return;
    }
    NSPipe *out = [NSPipe pipe];
    NSTask *t = [NSTask new];
    t.executableURL = NSBundle.mainBundle.executableURL;
    t.arguments = @[@"--sharpen", self.game];
    t.standardOutput = out; t.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSMutableData *partial = [NSMutableData data];
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *data = h.availableData;
        if (!data.length) h.readabilityHandler = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (t != self.sharpener) return;
            if (!data.length) {
                [t waitUntilExit];
                self.sharpener = nil;
                self.sharpen_all.title = @"Do All Now";
                if (t.terminationStatus == 0) self.hint.stringValue = @"The textures of the whole game are sharp.";
                else if (t.terminationStatus != 2) self.hint.stringValue = @"Not all textures could be sharpened. Do All Now tries the rest again.";
                return;
            }
            [partial appendData:data];
            NSRange nl;
            while ((nl = [partial rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, partial.length)]).location != NSNotFound) {
                NSString *line = [[NSString alloc] initWithData:[partial subdataWithRange:NSMakeRange(0, nl.location)] encoding:NSUTF8StringEncoding];
                [partial replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
                NSRange after = [line hasPrefix:@"PROGRESS "] ? [line rangeOfString:@" " options:0 range:NSMakeRange(9, line.length - 9)] : NSMakeRange(NSNotFound, 0);
                if (after.location != NSNotFound) self.hint.stringValue = [line substringFromIndex:after.location + 1];
                else if ([line hasPrefix:@"The"]) self.hint.stringValue = line;      /* why it cannot start */
            }
        });
    };
    if (![t launchAndReturnError:nil]) { out.fileHandleForReading.readabilityHandler = nil; self.hint.stringValue = @"This app is damaged. Download it again."; return; }
    self.sharpener = t;
    self.sharpen_all.title = @"Stop";
    [self.textures selectItemAtIndex:0];
}
- (void)stop_task
{
    [self stop_sharpening];
    if (self.task.isRunning) {
        NSTask *t = self.task;
        stop_tree(t.processIdentifier);
        [t waitUntilExit];
    }
    self.task = nil;
    if (self.awake) { [NSProcessInfo.processInfo endActivity:self.awake]; self.awake = nil; }
}
- (void)fail:(NSString *)problem details:(NSString *)details
{
    self.problem = problem;
    self.details = details;
    [self show:FAILED];
}
/* Runs a script that prints its PROGRESS, and shows it. even: from where on it runs at an even pace; settled: how much of that
   it takes for an estimate. done gets how it ended and what else it printed, unless the player went elsewhere meanwhile. */
- (void)run:(NSTask *)t output:(NSPipe *)out even:(double)even settled:(double)settled reason:(NSString *)reason done:(void (^)(int status, NSString *details))done
{
    int run = self.run;
    self.bar.value = 0;
    self.awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityIdleSystemSleepDisabled reason:reason];
    NSMutableString *other = [NSMutableString string];             /* output that is not progress: error details */
    NSMutableData *partial = [NSMutableData data];
    __block double first = -1, last = 0;                           /* where and when the time estimate starts */
    __block CFTimeInterval begun = 0;
    void (^line_in)(NSString *) = ^(NSString *line) {
        if (![line hasPrefix:@"PROGRESS "]) { [other appendFormat:@"%@\n", line]; return; }
        NSScanner *s = [NSScanner scannerWithString:[line substringFromIndex:9]];
        double p = 0;
        if (![s scanDouble:&p]) return;
        /* what an earlier setup left done passes in a moment */
        double now = CACurrentMediaTime();
        if (p >= even && (first < 0 || (p > last && now - begun < 3))) { first = p; begun = now; }
        last = p;
        NSString *what = [[s.string substringFromIndex:s.scanLocation] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        double spent = now - begun;
        if (first >= 0 && p - first > settled && spent > 15 && p < 0.95) {
            int minutes = (int)ceil(spent / (p - first) * (1 - p) / 60);
            what = [what stringByAppendingFormat:minutes > 1 ? @" · about %d minutes left" : @" · about a minute left", minutes];
        }
        self.bar.value = p;
        self.status.stringValue = what;
    };
    void (^finished)(void) = ^{
        [t waitUntilExit];
        if (run != self.run) return;
        [self stop_task];
        done(t.terminationStatus, other.length > 6000 ? [other substringFromIndex:other.length - 6000] : other);
    };
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *data = h.availableData;
        if (!data.length) { h.readabilityHandler = nil; dispatch_async(dispatch_get_main_queue(), finished); return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (run != self.run) return;
            [partial appendData:data];
            NSRange nl;
            while ((nl = [partial rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, partial.length)]).location != NSNotFound) {
                line_in([[NSString alloc] initWithData:[partial subdataWithRange:NSMakeRange(0, nl.location)] encoding:NSUTF8StringEncoding] ?: @"");
                [partial replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
            }
        });
    };
    self.task = t;
    NSError *err = nil;
    if (![t launchAndReturnError:&err]) {
        out.fileHandleForReading.readabilityHandler = nil;
        self.task = nil;
        [self stop_task];
        done(-1, err.localizedDescription);
    }
}
static bool has_space(void)
{
    NSNumber *space = nil;
    [[NSURL fileURLWithPath:support_dir()] getResourceValue:&space forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    return !space || space.longLongValue >= SETUP_FREE_BYTES;
}
- (void)convert
{
    if (!has_space()) {
        [self fail:[NSString stringWithFormat:@"Setup needs %lld GB of free disk space for a while. Free some space and try again.", SETUP_FREE_BYTES >> 30] details:nil];
        return;
    }
    NSPipe *out = [NSPipe pipe];
    [self run:converter_task(@[self.game, cache_dir()], out) output:out even:0.1 settled:0.05 reason:@"Setting up the game" done:^(int status, NSString *details) {
        if (status == 0) [self make_weapons];
        else if (status < 0) [self fail:@"The converter in this app can't be started. Download the app again." details:details];
        else [self fail:@"Something went wrong while the game was converted. Try again; setup continues where it stopped. If it happens again, use Copy Details and report the problem on GitHub."
                details:details.length ? details : @"The converter stopped without a message."];
    }];
}
/* Without them the game has its own weapons, so nothing here keeps the player from playing. */
- (void)make_weapons
{
    if (self.weapons_made) { [self ready]; return; }
    if (!has_space()) {
        self.weapons_problem = [NSString stringWithFormat:@"The new weapons need %lld GB of free disk space for a while. Until then the game shows its old ones.", SETUP_FREE_BYTES >> 30];
        [self ready];
        return;
    }
    [self show:WEAPONS];
    NSPipe *out = [NSPipe pipe];
    [self run:python_task(@"blender/make.py", @[@"--progress", self.game, weapons_path()], out) output:out even:0 settled:0.2 reason:@"Making the weapons" done:^(int status, NSString *details) {
        self.weapons_made = status == 0;
        if (status) {
            NSLog(@"the weapons could not be made (%d): %@", status, details);
            self.weapons_problem = @"The new weapons couldn't be made, so the game shows its old ones. This app tries again the next time you open it.";
        }
        [self ready];
    }];
}
- (void)ready
{
    const bool waited = self.state == SETUP || self.state == WEAPONS;
    [self show:READY];
    if (waited && !NSApp.isActive) [NSApp requestUserAttention:NSInformationalRequest];
}
- (IBAction)skip_weapons:(id)sender
{
    (void)sender;
    self.run++;
    [self stop_task];
    [self show:READY];
}

/* ---- buttons */
- (IBAction)choose:(id)sender
{
    (void)sender;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = YES; p.canChooseFiles = YES;
    p.allowedContentTypes = @[UTTypeFolder, [UTType typeWithFilenameExtension:@"exe"]];
    p.message = @"Choose your F.E.A.R. game folder (the folder with FEAR.exe in it).";
    p.prompt = @"Choose";
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !p.URL) return;
        dispatch_async(dispatch_get_main_queue(), ^{ [self use:p.URL.path]; });
    }];
}
- (IBAction)help:(id)sender
{
    (void)sender;
    NSAlert *a = [NSAlert new];
    a.messageText = @"Where do I get the game folder?";
    a.informativeText = @"F.E.A.R. was only made for Windows, so this app needs the files of the Windows version you own.\n\n"
        "1. Install F.E.A.R. on a Windows PC, or on this Mac with CrossOver. Any version works if its FEAR.exe has no copy protection. "
        "The one from GOG.com has none; discs and Steam usually do.\n\n"
        "2. From a PC, copy the whole game folder to this Mac. It is the folder with FEAR.exe in it. "
        "With CrossOver, you don't need to copy anything: use Search Again.";
    [a addButtonWithTitle:@"OK"];
    [a beginSheetModalForWindow:self.window completionHandler:nil];
}
- (IBAction)retry:(id)sender { (void)sender; [self found:self.game]; }
- (IBAction)copy_details:(id)sender
{
    (void)sender;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[self.details stringByReplacingOccurrencesOfString:NSHomeDirectory() withString:@"~"] forType:NSPasteboardTypeString];
}
- (IBAction)play:(id)sender
{
    (void)sender;
    NSString *problem = folder_problem(self.game, NULL);            /* the folder may have moved while the window was open */
    if (!has_game(self.game) || problem) {
        self.problem = has_game(self.game) ? problem : @"The game folder is no longer there.";
        [self show:NO_GAME];
        return;
    }
    write_resolution(sizes[self.resolution.indexOfSelectedItem][0], sizes[self.resolution.indexOfSelectedItem][1]);
    [NSUserDefaults.standardUserDefaults setBool:self.display.indexOfSelectedItem == 1 forKey:@GP_WINDOW_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.contact.indexOfSelectedItem == 1 forKey:@GP_CONTACT_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.volumetric.indexOfSelectedItem == 1 forKey:@GP_VOLUMETRIC_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.torch.indexOfSelectedItem == 0 forKey:@GP_TORCH_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.flash.indexOfSelectedItem == 0 forKey:@GP_FLASH_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.pbr.indexOfSelectedItem == 0 forKey:@GP_PBR_KEY];
    [NSUserDefaults.standardUserDefaults setBool:self.textures.indexOfSelectedItem == 0 forKey:@GP_TEXTURES_KEY];
    [NSUserDefaults.standardUserDefaults setInteger:self.blur.indexOfSelectedItem forKey:@GP_BLUR_KEY];
    [NSUserDefaults.standardUserDefaults setInteger:self.sound.indexOfSelectedItem forKey:@GP_SOUND_KEY];
    self.play = YES;
    [self wake];
}
/* the event loop of gp_launcher_prepare waits for the next event */
- (void)wake
{
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}
- (BOOL)windowShouldClose:(NSWindow *)sender { (void)sender; self.quit = YES; [self wake]; return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app { (void)app; self.run++; [self stop_task]; return NSTerminateNow; }
@end

/* The game's options menu gets the choices that are newer than the converter (port/menu/menu.py): once, in less than a second */
static void renew_menu(NSString *game)
{
    NSString *archive = [cache_dir() stringByAppendingPathComponent:@"FEARMac.Arch00"];
    NSData *now = [NSData dataWithContentsOfFile:archive], *mark = [@"PerformanceOptionSetting_MacFXTemporal" dataUsingEncoding:NSASCIIStringEncoding];
    if (!now || [now rangeOfData:mark options:0 range:NSMakeRange(0, now.length)].location != NSNotFound) return;       /* none: a version of the game whose menu cannot be changed */
    NSTask *t = python_task(@"menu/menu.py", @[game, archive], NSFileHandle.fileHandleWithStandardError);
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) { gp_log("the options menu was not renewed: %s", e.localizedDescription.UTF8String); return; }
    [t waitUntilExit];
    gp_log("the options menu %s", t.terminationStatus ? "was not renewed" : "has the choices of this version");
}

void gp_launcher_prepare(char *game_out, size_t game_cap, char *cache_out, size_t cache_cap)
{
    @autoreleasepool {
        gp_app_init();
        if (!is_file([converter_dir() stringByAppendingPathComponent:@"tools/convert.py"]))
            alert_and_exit(@"Incomplete app", @"The converter is missing from this app. Run the runtime from a terminal with a cache and game folder, or rebuild the app.");
        LauncherController *c = [LauncherController new];
        id<NSApplicationDelegate> before = NSApp.delegate;
        NSApp.delegate = c;
        NSMenu *bar = [NSMenu new], *app = [NSMenu new];
        NSMenuItem *item = [NSMenuItem new];
        [app addItemWithTitle:@"Quit F.E.A.R." action:@selector(terminate:) keyEquivalent:@"q"];
        item.submenu = app;
        [bar addItem:item];
        NSMenu *menu_before = NSApp.mainMenu;
        NSApp.mainMenu = bar;
        [c build];
        [c search:nil];
        [c.window center];
        [NSApp activateIgnoringOtherApps:YES];
        [c.window makeKeyAndOrderFront:nil];
        /* An event loop in the default mode, not a modal one: menu actions such as Quit come from the run loop. */
        while (!c.play && !c.quit)
            @autoreleasepool {
                NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantFuture inMode:NSDefaultRunLoopMode dequeue:YES];
                if (e && e.type != NSEventTypeApplicationDefined) [NSApp sendEvent:e];
            }
        [c.window orderOut:nil];
        c.run++;
        [c stop_task];
        if (!c.play) exit(0);
        renew_menu(c.game);
        NSApp.delegate = before;
        NSApp.mainMenu = menu_before;
        snprintf(game_out, game_cap, "%s", c.game.fileSystemRepresentation);
        snprintf(cache_out, cache_cap, "%s", cache_dir().fileSystemRepresentation);
    }
}
