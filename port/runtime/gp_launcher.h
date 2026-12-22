/* The launcher window's pictures (gp_launcher_art.m) and its window (gp_launcher.m). */
#ifndef GP_LAUNCHER_H
#define GP_LAUNCHER_H
#import <AppKit/AppKit.h>

/* The app contains no game art. The background and the logo are read from the player's own game folder when it is known;
   nil when the archive does not have them (the drawn versions below stay in place). */
CGImageRef gp_art_game_background(NSString *game) CF_RETURNS_RETAINED;
CGImageRef gp_art_game_logo(NSString *game) CF_RETURNS_RETAINED;      /* white letters with alpha */
NSImage *gp_art_game_icon(NSString *game);

/* our own drawing, shown before the game is found */
CGImageRef gp_art_drawn_background(size_t w, size_t h) CF_RETURNS_RETAINED;

#endif
