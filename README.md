# F.E.A.R. for Apple silicon — preview

Unofficial native macOS port of the single-player game F.E.A.R. for Apple silicon Macs. It does not use Rosetta,
Wine, CrossOver, emulation or a JIT. The game's x86 code is statically recompiled to ARM64 on your Mac, and a native
runtime provides the Windows, Direct3D 9 (drawn with Metal 4), DirectSound and DirectInput calls the game makes.

You need an Apple silicon Mac running macOS 26 or later, and your own copy of the game. This download contains no
game files and no code derived from the game.

## Install

You need your own Windows copy of F.E.A.R., any version, whose `FEAR.exe` has **no copy protection**. The GOG version has
none and is the one the port is tested with. See [Supported copies](#supported-copies).

1. **Get your game folder onto the Mac.** This is the folder that has `FEAR.exe` in it. You can keep it anywhere, for
   example in Downloads. If you don't have it yet, see [Where to get the game folder](#where-to-get-the-game-folder).
2. **Download the app.** Get `FEAR-Native-macOS-ARM64.dmg` from the
   [latest release](https://github.com/Alyx-ML/F.E.A.R-MacOS/releases/latest), open it, and drag **FEAR Native** onto
   **Applications**.
3. **Open the app and allow it once.** The first time, macOS says it can't check the app, because it isn't registered
   with Apple:
   - Click **Done** in that message (not Move to Trash).
   - Open **System Settings > Privacy & Security** and scroll down to the message about FEAR Native.
   - Click **Open Anyway** and confirm.
4. **Wait for the setup, then press Play.** The launcher finds your game folder and sets the game up by itself. This takes
   about 6 minutes on an M4 Pro, longer on a slower Mac, and happens only once. Then it makes the new models, which takes
   several minutes more; you can also play first and leave that for later.

From then on, open the app and press **Play**. The launcher also lets you choose the resolution and **Full Screen** or
**Window**. Control-Command-F switches between the two during the game.

### If something goes wrong

| What you see | What to do |
|---|---|
| "Where is F.E.A.R.?" | Drag your game folder onto the launcher window. |
| "FEAR.exe has copy protection" | This copy can't be converted. See [Supported copies](#supported-copies). |
| "This version of F.E.A.R. hasn't been tested" | You can play. Please report what doesn't work in a [new issue](https://github.com/Alyx-ML/F.E.A.R-MacOS/issues/new). |
| "This copy of the game is incomplete" | Some files were not copied. Copy the whole game folder again. |
| "Setup didn't finish" | Press **Try Again**. If it fails again, press **Copy Details** and paste them into a [new issue](https://github.com/Alyx-ML/F.E.A.R-MacOS/issues/new). |
| The game closes by itself | Attach the file `FEAR Native.log` to a [new issue](https://github.com/Alyx-ML/F.E.A.R-MacOS/issues/new). In the Finder, choose **Go > Go to Folder** and enter `~/Library/Logs`. The file covers the last game only. |
| macOS asks to let the app into Downloads, Desktop or Documents | Allow it. The app only looks for your game folder there. |

### Where to get the game folder

F.E.A.R. was only made for Windows, so its installer doesn't run on a Mac by itself. Use one of these:

- **A Windows PC:** install the game there, then copy the whole game folder to your Mac with a USB drive or over the
  network. For the GOG version, the folder is usually `C:\GOG Games\F.E.A.R. Platinum Collection`.
- **CrossOver or Wine on your Mac:** install the game with it. You don't have to copy anything: the launcher also looks in
  CrossOver's and Wine's drives.

The expansions (`FEARXP` and `FEARXP2`) are not used. You can leave those two folders out to save about 9 GB.

### Supported copies

| Copy | Works? |
|---|---|
| GOG (F.E.A.R. Platinum Collection, 1.08) | Yes. This is the tested version. |
| Any other version or language without copy protection | Accepted, but not tested. The launcher tells you so. |
| Copies with SecuROM, SafeDisc or Steam protection on `FEAR.exe` | No. The protection encrypts the program, so there is no readable code to convert. The launcher detects this and tells you. |

Many disc and Steam copies are protected. The launcher checks your copy first and never changes it, so you can just try it.

### What the setup does

The setup converts the game's code for your Mac's processor. It needs 2 GB of free disk space while it runs and keeps about
90 MB in `~/Library/Application Support/FEAR Native/`, and about another 975 MB for the new models. Nothing else has to be installed, and your game folder is not
changed. If you quit during the setup, it continues where it stopped. It runs again by itself after an update of the app.

## Graphics options

The Mac version adds these options to the game's own menu, under **Options > Performance > Advanced video card options >
Mac**. Use the mouse to pick a group on the left. Changes apply when you leave the Performance page and are saved with
your player profile.

| Option | Values | Default | What it does |
|---|---|---|---|
| Anti-Aliasing | Off, SMAA 1x, MetalFX Temporal, SMAA 2x | SMAA 2x | Smooths jagged edges. SMAA 2x (T2x) also combines two frames, which calms fine lines that flicker. MetalFX Temporal combines many and takes the place of SMAA. |
| Ambient Occlusion (CORTAO) | Off, Low, Medium, Maximum | Medium | Keeps bounced light out of corners, creases and the places where objects touch, down to the relief of a surface. The light of lamps and of the flashlight keeps some of that darkness too, and colored surfaces tint their own corners. |
| Bloom (Dual Kawase) | Off, Low, Medium, Maximum | Low | Bright lights glow softly. |
| Contact-Hardening Shadows (PCSS) | Off, Low, Medium, Maximum | Medium | Shadows are sharp at the point of contact and soften with distance, more so under large lamps. The game's fill lamps, which have no shadows in the original, get them too. Off uses the original stencil shadows. |
| HDR Display Output (EDR) | Off, On | On | Lamps, bright sky, sparks and highlights rise above normal white, with their color and detail, on Apple XDR and other HDR displays. Shadows and midtones stay as they are. |
| HDR Paper White | Automatic, 80 to 500 nits | Automatic | Brightness of the white of menus and normal surfaces. |
| HDR Peak Brightness | Automatic, 400 to 4000 nits | Automatic | The brightest light the picture uses. |
| HDR Test Image | Off, On | Off | With HDR on, shows a test image for the two settings above. |
| Indirect Light | Off, Low, Medium, Maximum | Medium | Lit surfaces and the sky light what is around them, in their own color, and go on doing so when you look away. Walls stop that light even before you have seen them. The flat light the game fills its rooms with goes where the bounced light goes: dark corners get darker, places next to a lit wall get lighter, and the picture as a whole stays as bright as it was. |
| Reduced Color Banding | Off, On | On | 16 bits per color and dithering, for smooth gradients in fog, smoke and dark rooms. |
| MetalFX Upscaling | Off, Performance (50%), Balanced (59%), Quality (67%), Full Size | Off | Draws the 3D picture smaller and scales it up; menus and the HUD keep the full resolution. All settings also scale the finished picture to the window, and Full Size does only that. See MetalFX Temporal below. |
| Screen-Space Reflections | Off, Low, Medium, Maximum | Medium | Polished floors, metal and glass mirror what is on the screen, using the game's own specular maps. |
| Tone Mapping | Original, GT7 | GT7 | GT7 brightens the middle and keeps detail and color in bright lights that the original clips to white. Shadows stay about as dark as in the original. GT7 also brings the [look of a film camera](#the-look-of-a-film-camera); Original leaves it out. |

#### The look of a film camera

With GT7 tone mapping the picture gets a color grade: cool shadows, warm lights and more contrast in the middle tones, while the
picture as a whole stays as bright as it was. The corners are slightly darker, except in dim rooms, the glow of lamps (Bloom) turns
reddish at its edge, and there is a very fine film grain. The HUD and the menus stay as they are.

The background gets soft in scenes where you hold no weapon, in slow motion and, a little, while aiming. What you look at, everything
in front of it and your weapon stay sharp. In all other play nothing is blurred.

**Contact Shadows** are a setting of the launcher, next to Resolution and Display, and on by default. They add small, sharp
shadows where objects touch a surface, and need Contact-Hardening Shadows (PCSS).

**Volumetric Light** is another setting of the launcher, on by default. The air in the light of lamps and of the flashlight
glows a little, and what stands in the light throws its shadow through it. Gun smoke and dust are lit as well: they are bright
under a lamp and dark in the shadow. It needs Contact-Hardening Shadows (PCSS) too.

The flashlight always throws shadows, which the original game does not have: people, walls and objects throw moving shadows in
its light, with soft edges further from what casts them. They do not depend on any setting. The light is held out to the left, at
about the height of the eyes, so that furniture throws its shadow onto the floor. Surfaces are lit from there as well, so that
bumps and edges show. The beam has a bright middle, a softer ring and an edge that fades out, with as much light in all as the
original's. With ambient
occlusion on, corners and the places where things touch also stay darker in the light of lamps and of the flashlight.

**Gunfire Light** is off by default. In the original game the light of a shot ends after a few meters. Switch it on in the
launcher, and shots and other flashes light up what is around them about three times as far, with moving shadows. It needs
Contact-Hardening Shadows (PCSS). The port tells gunfire from lamps by how the light flickers, so a flickering lamp or a passing
vehicle can now and then light its surroundings for a moment.

**MetalFX Temporal**, in the game's Anti-Aliasing option, combines several frames into one, so that fences, blinds and thin edges look
cleaner. It takes the place of SMAA, and with MetalFX Upscaling also of the plain scaler. It costs more than SMAA, see below.

**Realistic Materials** are off by default too, because they change the original look. Switch them on in the launcher, and the
lamps light every surface by the rules of physically based rendering (PBR): bare metal, paint, concrete, tiles and skin each
catch the light in their own way. How shiny a surface is comes from the game's own textures, and what it is made of from the
game's material files. Walls, floors and objects also get finer relief, which a small neural network makes from the game's
textures on your Mac. This happens while you play, so the relief appears bit by bit the first time you visit a place; it is
then kept in `~/Library/Caches/FEAR Native`. Glass, screens and paper keep the game's own relief.
Faces, arms and hands get fine pores and a natural sheen, the edge of a shadow turns warm where light goes through the skin, and
eyes that a lamp reaches have a small wet glint.

The weapon in your hands and your sleeves and gloves get more: finer relief, a weave in the cloth, and worn edges and bare steel
that shine where polymer and rubber stay matte. With Ambient Occlusion on, the gaps between hand, weapon and sleeve are darker;
with Reflections on, the metal softly mirrors the room, and with Indirect Light on it takes on some of its color. What a weapon
would mirror is mostly behind you, so this is a blurred stand-in made from the picture, not a true reflection.

**Sharper Textures** are always on. Neural networks made for the textures of old games
redraw those of the walls, floors, objects and people at twice their size, with more detail and without the stains and blocks of
their compression. They run on your Mac's Neural Engine while you play, in two rounds: the first time you visit a place, its textures
get sharper within a minute or two, about one per second. Then a larger network draws finer detail and more contrast into the walls, floors,
objects, uniforms and gear, one texture every 3 to 50 seconds; faces and other skin stay as the first network drew them, because
the larger one makes skin blotchy. Both rounds begin with what fills most of the screen. The results are kept in `~/Library/Caches/FEAR Native`, and what is left when you quit
goes on the next time you are there. Only the best version of each texture stays on the disk. macOS first prepares the larger network, once, which takes two to three minutes in the background. The detail of walls, floors and objects is also made to stand out from a few meters away.
Your weapon, sleeves and gloves go through the larger network a second time and end up at four times their size. That takes about
a minute for each weapon, once, after you first hold it.

The original game shows 2,338 pictures on surfaces: colors, glowing signs and screens, bullet holes, blood, and the paintings of the
menus. The finished textures of all of them should take about 550 megabytes on the disk. Smoke, fire and flashes stay as they are,
because they are soft on purpose, and so do the HUD, skies that are cube maps, pictures smaller than 16 pixels, and the maps that
hold numbers instead of colors, such as shininess; Realistic Materials takes care of the relief.

**New weapons, gloves and sleeves** are part of the game for everyone, on the game's own animations. Every weapon keeps the shape, the parts,
the markings and the colors that it has in the game, but is made again from scratch with 14 to 34 times the triangles: round barrels, real
screws, seams, vents and checkering, engraved lettering, and surfaces that tell bare steel, paint, polymer and rubber apart. There are 13:
the pistol, also when you carry two, the submachine gun, the assault rifle, the shotgun, the semi-automatic rifle, the nail gun, the
particle weapon, the repeating cannon, the rocket launcher, the grenade, the proximity mine, the remote bomb and its detonator. They take
their tone and wear from your copy of the game, so the app makes them on your Mac: once, at the end of the setup.
None of the game's own models are in this repository or in the app. You need not wait: **Play Now with the Old Models** starts the game
at once, and the app goes on the next time you open it. The result, with the people and the things below, takes about 975 megabytes in
`~/Library/Application Support/FEAR Native/Models`.

**Finer people and things in the levels** are made in the same step. Betters, Jin Sun-Kwon and Jankowski get the shape that their own
textures describe. In the single-player levels of the game and both expansions, barrels are round with real ribs, rims and lids, wooden
crates have raised boards and frames, and phones, PC towers, extinguishers, chairs and lamps are rounder or have raised details. They keep
the game's textures, collisions and shadows. Multiplayer levels are not changed.

**Motion Blur** is always on, and only for what moves by itself, along its own path on the screen: enemies, your weapon and arms while
you reload, and thrown or fired objects. The camera never blurs the picture. The blur is equally long at any frame rate.

Highlights on wet floors, metal and tiles are always calmed, so that they sparkle less while you move.

Smoke, dust and sparks always fade out where they meet a wall or the floor, instead of being cut off in a straight line.

16x anisotropic texture filtering is always on, whatever the game's own texture filtering option says. The game's own
anti-aliasing option has no effect; use Anti-Aliasing.

To calibrate HDR, turn on HDR Display Output and the HDR Test Image, then raise HDR Peak Brightness until the disc in the
white square just disappears while the ring around it stays visible. macOS does not report the brightness of the screen in
nits; the port estimates it, so the nit values are approximate.

At 1920x1080 on an M4 Pro, the lobby at the start of the Admin level runs at about 110 frames per second with every option
on Medium, 85 on Maximum and 155 on Maximum with MetalFX Quality, contact shadows included. HDR was off.
Volumetric Light was added later and takes about a quarter of a millisecond more per frame (measured in Bishop Rescue). It is
left out for lights as large as a landscape, such as the sun. The shadows of the flashlight take about half a millisecond while the
flashlight is on, and the light on smoke about a tenth or less while there is smoke (both measured in Docks).
Motion Blur takes about 0.4 milliseconds (Docks, all on Medium).
Gunfire Light took about 2.5 milliseconds more while firing in Docks, everything a shot adds included, such as smoke and sparks.
MetalFX Temporal takes about 5 milliseconds at 1920x1080 and more on larger screens. In Bishop Rescue with everything on Maximum,
a frame took 13.4 milliseconds at full resolution with SMAA, 9.4 with MetalFX Performance and Temporal, and 5.2 with MetalFX
Performance alone; if you need every frame, choose SMAA.
The film look takes about 0.9 milliseconds, and the soft background about 1 more while there is one (1920x1080, measured with saved
pictures and a made-up room, not in the game).
The bounce light that stays takes about 0.3 milliseconds (Bishop Rescue). Since then it also looks at the walls of the level, and
shapes the game's flat light. The main parts of that added about 0.2 to 0.3 milliseconds in a made-up test room at 960x540; it
has not been measured in the game.
The walls take up to about 150 megabytes of memory, depending on the level.
Realistic Materials take up to about 0.3 milliseconds (Docks and Bishop Rescue), and about 180 megabytes of memory in Docks.
The shadows and reflections on the weapon take about another 0.4 (Docks).
Sharper Textures take about 0.2 milliseconds and 200 megabytes of memory in Docks; they are compressed to ASTC 4x4.
While the larger network is still drawing, a frame takes about 0.8 milliseconds more (Bishop Rescue, 7.1 instead of 6.2). They
use at most an eighth of the memory that macOS gives to graphics; textures beyond that stay as they are.

The game's own automatic detection is switched off: it took every Mac for a slow computer and chose the lowest settings.
**Auto-detect** is gone from the Performance page, and so are the box "Detecting System Performance" and the warnings about too
little video memory.

## Supported

- The original game, in any version without copy protection (see [Supported copies](#supported-copies)). The expansions are
  not supported.
- Single-player only.
- Keyboard and mouse. Xbox and PlayStation controllers work (SDL3); bindings are in `gamepad.cfg`.
- Aim assist for controllers: shots turn towards an enemy within about 5 degrees of the crosshair, on every difficulty. The
  camera is not slowed down or moved. It is the game's own assist, which the PC version ships switched off. It rests while
  you aim with the mouse and during a grenade throw. To switch it off, put `aim_assist = off` in
  `~/Library/Application Support/FEAR/gamepad.cfg` and start the game again.
- Full screen or a window. The picture keeps its shape, with black bars when the screen has a different one.

## 3D sound

Every sound that has a place in the level comes from there, also machines, fires and speech, which the original plays from straight
ahead or only left and right. Music, menus and what you hold in your own hands have none and stay in stereo. Walls muffle what is behind them, and the echo is that of the room you are in: the
port traces it against the shape of the level with Valve's Steam Audio. This stands in for the EAX hardware sound of the
original, which no Mac has. **3D Sound** in the launcher is on by default:

- *Automatic* asks your Mac whether you wear headphones. Wireless devices count as headphones.
- *Headphones* places sounds all around you, also behind and above.
- *Speakers* places them between left and right.
- *Off* is the plain stereo of the original game.

The game's own switches for EAX and hardware sound in Options > Audio have no effect while 3D Sound is on.

## Known problems

- The echo knows the parts of a level that you have seen, so a new area needs a moment to get its own. All walls count as the same
  material, and doors that move do not count.

- The aim assist has not been played with yet, only checked against the game's code and data.
- Separate button for Activate (doors, items) is not mapped on the controller.
- Not tested on a Mac without Xcode; tested on one Mac only.
- MetalFX and HDR have had little checking on real displays.
- Gunfire Light has been checked with the submachine gun and bullet impacts, not yet with explosions or enemy fire.
- MetalFX Temporal can leave faint trails behind things that move quickly.
- Your own weapon and arms, and what is right beside the flashlight, throw no shadow in its light.
- With Contact-Hardening Shadows (PCSS) off, the beam of the flashlight is not visible in the air.
- Offscreen views, such as security monitors and mirrors, keep the original shadows and have no ambient occlusion,
  screen-space reflections, indirect light or volumetric light.
- Screen-space reflections only know what is on the screen: reflections fade out towards its edges.
  Bounce light knows the walls of the level, but the light on them only from what you have seen within about 16 meters. So a room
  you enter needs a moment to fill with light, and a lamp that goes out behind you still lights the room until you look at that
  place again.

## Build from source

Needs Xcode (macOS 26+ SDK), Homebrew `llvm`, `lld`, `sdl3`, a standalone CPython 3.12 (for example from `uv`), the
`capstone` and `pefile` Python packages installed into `port/.pydeps`, and the official LDC compiler
(osx-arm64 release) unpacked at `port/third_party/ldc`.

    cd port
    tools/package.sh

This builds the SR recompiler, `llasm`, the runtime and the bundled converter toolchain, and writes
`port/dist/FEAR Native.app` (ad-hoc signed). `tools/make_dmg.sh` then makes the disk image in `release/`. `tools/build_dev.sh` builds only the runtime for development.

## Credits and licences

The static recompiler is SR/SRW by Roman Pauer (MIT), kept in `port/third_party/SR` with the changes this port needed.
Controller support is based on EchoPatch by Wemino (github.com/Wemino/EchoPatch, GPL-3.0): the byte signatures used to find the game's input functions, and the default button layout, come from it. Ambient occlusion is CORTAO, which builds on Intel's XeGTAO (both MIT). The PCSS shadows are ported from vwa-code by Andrey Proskurin and
UnityPCSS by TheMasonX (both MIT). The contact shadows are ported from Bend Studio's Screen Space Shadows (Apache-2.0, Copyright 2023 Sony Interactive Entertainment). The tone mapping is Polyphony Digital's GT7 tone mapping (MIT). The anti-aliasing is SMAA by Jorge Jimenez, Jose I. Echevarria, Belen Masia, Fernando Navarro and Diego Gutierrez (MIT). The indirect light uses the visibility bitmask that Therrien, Levesque and Gilet published in 2023; its handling of bright samples and of the edges of the screen follows the SSIL shader of the Godot Engine, which derives from Intel's ASSAO (both MIT). The bounce light that stays uses the light probes of Dynamic Diffuse Global Illumination, which Majercik, Guertin, Nowrouzezahrai and McGuire published in 2019. The finer relief of Realistic Materials is made by the normal map model of PBRify_Remix by Kim2091, and Sharper Textures by its upscalers 4x-PBRify_RPLKSRd_V3 and 4x-PBRify_UpscalerV4 (all CC0). The bloom uses the dual Kawase filter that Marius Bjørge presented at SIGGRAPH 2015. The 3D sound is Steam Audio by Valve (Apache-2.0). The app bundles LLVM/LLD, zstd, z3, CPython, SDL3,
capstone and pefile; their licences are in the app under `Contents/Resources/licenses`. See `LICENSE.md`.
"F.E.A.R." is a trademark of its owners; this project is not affiliated with them.
