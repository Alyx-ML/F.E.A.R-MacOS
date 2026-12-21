# F.E.A.R. for Apple silicon — preview

Unofficial native macOS port of the single-player game F.E.A.R. for Apple silicon Macs. It does not use Rosetta,
Wine, CrossOver, emulation or a JIT. The game's x86 code is statically recompiled to ARM64 on your Mac, and a native
runtime provides the Windows, Direct3D 9 (drawn with Metal 4), DirectSound and DirectInput calls the game makes.

You need an Apple silicon Mac running macOS 26 or later, and your own copy of the game. This download contains no
game files and no code derived from the game.

## Use

1. Download `FEAR-Native-macOS-ARM64.zip` from the Releases page and unzip it.
2. Open **FEAR Native.app**. It looks for your F.E.A.R. folder and shows it in the launcher. Use **Change…** if it
   picked the wrong one or found none. The folder is the installed game (it contains `FEAR.exe` and the `.Arch00` files).
3. Choose a resolution, then press **Play**.

The first launch converts the game on your Mac. This takes about 6 minutes, uses several GB of memory and about
90 MB of disk space, and needs nothing installed. Later launches start straight away. The result is stored in
`~/Library/Application Support/FEAR Native/` and is rebuilt automatically if the game files or the app change.
Your game folder is not modified.

Downloaded apps with an ad-hoc signature need approval the first time: open System Settings > Privacy & Security and
choose Open Anyway. The app is not notarized.

## Graphics options

The Mac version adds these options to the game's own menu, under **Options > Performance > Advanced video card options >
Mac**. Use the mouse to pick a group on the left. Changes apply when you leave the Performance page and are saved with
your player profile.

| Option | Values | Default | What it does |
|---|---|---|---|
| Anti-Aliasing (SMAA) | Off, SMAA 1x, SMAA 2x | SMAA 2x | Smooths jagged edges. SMAA 2x also combines two frames, which calms fine lines that flicker. |
| Ambient Occlusion (CORTAO) | Off, Low, Medium, Maximum | Medium | Darkens corners, creases and the places where objects touch. |
| Bloom (Dual Kawase) | Off, Low, Medium, Maximum | Low | Bright lights glow softly. |
| Contact-Hardening Shadows (PCSS) | Off, Low, Medium, Maximum | Medium | Shadows are sharp at the point of contact and soften with distance. Off uses the original stencil shadows. |
| HDR Display Output (EDR) | Off, On | Off | Shows bright lights above normal white on Apple XDR and other HDR displays. |
| HDR Paper White | Automatic, 80 to 500 nits | Automatic | Brightness of the white of menus and normal surfaces. |
| HDR Peak Brightness | Automatic, 400 to 4000 nits | Automatic | The brightest light the picture uses. |
| HDR Test Image | Off, On | Off | With HDR on, shows a test image for the two settings above. |
| Indirect Light | Off, Low, Medium, Maximum | Medium | Lit surfaces softly light what is around them, in their own color. |
| Reduced Color Banding | Off, On | On | 16 bits per color and dithering, for smooth gradients in fog, smoke and dark rooms. |
| MetalFX Upscaling | Off, Performance (50%), Balanced (59%), Quality (67%), Full Size | Off | Draws the 3D picture smaller and scales it up; menus and the HUD keep the full resolution. All settings also scale the finished picture to the window, and Full Size does only that. |
| Screen-Space Reflections | Off, Low, Medium, Maximum | Medium | Polished floors, metal and glass mirror what is on the screen, using the game's own specular maps. |
| Tone Mapping | Original, GT7 | GT7 | GT7 keeps detail and color in bright lights that the original clips to white. |

16x anisotropic texture filtering is always on, whatever the game's own texture filtering option says. The game's own
anti-aliasing option has no effect; use Anti-Aliasing (SMAA).

To calibrate HDR, turn on HDR Display Output and the HDR Test Image, then raise HDR Peak Brightness until the disc in the
white square just disappears while the ring around it stays visible. macOS does not report the brightness of the screen in
nits; the port estimates it, so the nit values are approximate.

At 1920x1080 on an M4 Pro, the first room of the Facility_Bypass level runs at about 60 to 65 frames per second with the
default settings, 120 to 130 with MetalFX Quality and 200 with MetalFX Performance. Turning Indirect Light off adds about 10
to the default settings.

## Supported

- One exact build of the game: `FEAR.exe` must match the SHA-256 in `port/tools/module_hashes.json`. Other builds
  are refused with a message rather than converted wrongly. Steam, retail and Platinum Collection copies may differ.
- Single-player only.
- Keyboard and mouse. Xbox and PlayStation controllers work (SDL3); bindings are in `gamepad.cfg`.
- 16:9 is preserved with black bars when the window has a different shape.

## Known problems

- Looping stereo sound (mostly ambience and music) is muted by default because it played with background distortion.
  The cause is not found yet.
- Separate button for Activate (doors, items) is not mapped on the controller.
- Not tested on a Mac without Xcode; tested on one Mac only.
- MetalFX and HDR have had little checking on real displays.
- Offscreen views, such as security monitors and mirrors, keep the original shadows and have no ambient occlusion or
  screen-space reflections or indirect light.
- Screen-space reflections and indirect light only know what is on the screen: reflections fade out towards its edges, and
  a lit wall stops lighting the room when you look away from it.

## Build from source

Needs Xcode (macOS 26+ SDK), Homebrew `llvm`, `lld`, `sdl3`, a standalone CPython 3.12 (for example from `uv`), the
`capstone` and `pefile` Python packages installed into `port/.pydeps`, and the official LDC compiler
(osx-arm64 release) unpacked at `port/third_party/ldc`.

    cd port
    tools/package.sh

This builds the SR recompiler, `llasm`, the runtime and the bundled converter toolchain, and writes
`port/dist/FEAR Native.app` (ad-hoc signed). `tools/build_dev.sh` builds only the runtime for development.

## Credits and licences

The static recompiler is SR/SRW by Roman Pauer (MIT), kept in `port/third_party/SR` with the changes this port needed.
Controller support is based on EchoPatch by Wemino (github.com/Wemino/EchoPatch, GPL-3.0): the byte signatures used to find the game's input functions, and the default button layout, come from it. Ambient occlusion is CORTAO, which builds on Intel's XeGTAO (both MIT). The PCSS shadows are ported from vwa-code by Andrey Proskurin and
UnityPCSS by TheMasonX (both MIT). The tone mapping is Polyphony Digital's GT7 tone mapping (MIT). The anti-aliasing is SMAA by Jorge Jimenez, Jose I. Echevarria, Belen Masia, Fernando Navarro and Diego Gutierrez (MIT). The indirect light uses the visibility bitmask that Therrien, Levesque and Gilet published in 2023. The bloom uses the dual Kawase filter that Marius Bjørge presented at SIGGRAPH 2015. The app bundles LLVM/LLD, zstd, z3, CPython, SDL3,
capstone and pefile; their licences are in the app under `Contents/Resources/licenses`. See `LICENSE.md`.
"F.E.A.R." is a trademark of its owners; this project is not affiliated with them.
