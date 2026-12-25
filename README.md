# Cat Cursor

Your Mac's pointer, replaced by a little cat that runs after your mouse. Or a fox. Or a bunny.

> Forked from [brocketdesign/cat-cursor](https://github.com/brocketdesign/cat-cursor) (v1.2) with visual polish, rolling mini yarn ball pointer, drag occlusion avoidance, and deep CPU/GPU/memory optimizations for macOS.

![Characters running and talking](docs/demo.gif)

macOS 14 or later, Apple Silicon and Intel · Built from source with `./build.sh`

## Enhancements in this fork

- **Rolling mini yarn ball pointer**: Replaces the default dot with a tiny coiled yarn ball (with a trailing thread wisp and character-matched accent colour) that rolls as you move or scroll and squishes slightly on click. Supports replacing all system cursor shapes (links, text, resize) globally, or toggling back to a simple dot / native system cursors from the menu bar `Pointer ▸` menu or **Customize → Cursor**.
- **Drag avoidance (no more occlusion)**: While dragging text, files, or windows, the cat smoothly shrinks, steps back behind the pointer (with extra upward clearance so its head never covers the hotspot), and fades to translucent (`Fade & step back`, or switchable to `Hide while dragging` / `Stay full size`). Playing with the yarn ball stays full opacity.
- **Refined cat styling**: Solid glowing amber eyes (`pupilSize: 0`) and velvety rim highlights on Midnight/Santa Paws, softer mochi cheeks, rounded kitten ears, and glossy eye catchlights across all characters.
- **Deep CPU, GPU & memory optimizations**:
  - Tight 4-vertex hardware bounding-box quad in Metal (`triangleStrip`) to skip ~75–82% of empty canvas tiles.
  - CPU-precomputed cone/AABB constants (`coneFast`) eliminating `sqrt` and division from the GPU inner loop, plus FP16 (`half4`) shading, reused `MTLRenderPassDescriptor`, and `makeCommandBufferWithUnretainedReferences()`.
  - GPU `CATransform3D` scaling around the feet (zero per-frame window resizing or `CAMetalLayer` drawable reallocations).
  - Adaptive frame pacing: 60Hz `CADisplayLink` when active → hands off to a coalesced 10Hz/4Hz `Timer` when idle/sleeping → **0Hz fully paused (0.0% CPU)** while hidden during typing, with instant 0ms wake on mouse/click/scroll/volume.
  - Event-driven CoreAudio volume listener (`AudioObjectAddPropertyListenerBlock`), background WindowServer polling skipped while idle, `StageView` auto-pause when occluded, double-buffered Metal drawables, and `malloc_zone_pressure_relief`.
  - Measured background idle footprint: **~0.6–0.8% steady CPU** (0.0% when hidden), **~35 MB RSS** / **20 MB `phys_footprint`**.
- **Command Line Tools build fix**: Passes `xcrun swiftc -sdk "$(xcrun --show-sdk-path)"` in `build.sh` so building works cleanly with CLT-only setups.

## Install

1. Download and open the zip, then drag **Cat Cursor** to your Applications folder.
2. Open it. macOS blocks it the first time, because the app isn't registered with Apple (that needs a paid developer account).
3. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.

The app asks for no permissions and never goes online. To turn the cat off, press Control-Option-Command-C or use its menu bar icon. Quitting brings your normal arrow back.

## What it does

![Every reaction](docs/reactions.png)

Clicks, scrolling, purring and dizzy falls have soft sound effects, and each animal has its own voice. Turn them on or off in the menu bar menu, or set the volume in the **Cursor** tab.

It also has a ball of yarn you can throw around the screen (in the menu bar menu).

## 12 characters

![The built-in characters](docs/characters.png)

## Make your own

Change the colours, pattern, eyes, ears, tail and accessories, use any emoji or your own picture, or press **Surprise me**. The app's icons change to match.

![The customize window](docs/make-your-own.png)

## Build it yourself

`./build.sh` builds the app, zips it and installs it in `~/Applications`. It needs Xcode's command line tools and nothing else.

| File | What's in it |
|---|---|
| `Pose.swift` | The moves |
| `Rig.swift` | The bones |
| `Renderer.swift` | The GPU drawing |
| `Follower.swift` | Reactions to the mouse |
| `Style.swift` | The built-in characters |

Your own styles are saved in `~/Library/Application Support/Cat Cursor/styles.json`. `CATCURSOR_DIR=$(mktemp -d) "build/Cat Cursor.app/Contents/MacOS/CatCursor" --logictest` runs the checks without moving your pointer. `promo/` draws the video and pictures, and `promo/sound.py` makes every sound and the music.

Inspired by the "Cat cursor" concept by [bitan paul (@bitan_builds)](https://x.com/bitan_builds/status/2136065279038029899). All code and drawings here were made from scratch.
