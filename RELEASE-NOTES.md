# Framecut 1.3.0

Fullscreen on my MacBook Air was leaving usable pixels beside the notch black. All I could think was **i paid for the whole goddamn screen**. That’s why I made Framecut. This release brings native macOS Picture in Picture, 14 real-time CRT and retro film shaders, and command-line flags for tools like `ani-cli`.

## What’s new since 1.2.0

- **Native macOS Picture in Picture.** Press **⌘⇧P** or click the PiP button to move the live video view (`CAOpenGLLayer` + active shaders) straight into macOS’s native PiP panel via `PIPViewController`, with native play/pause/return controls, aspect-locked resizing, and zero frame-copy overhead. Falls back to the built-in floating window if `PIP.framework` isn’t available.
- **14 real-time Retro TV / CRT / Film shaders.** GPU-accelerated GLSL 1.50 Core shader pipeline (completely bypassed when set to **Off**) with presets: **80s CRT**, **90s VHS**, **2000s Flat CRT**, **Japanese Retro**, **Arcade / PVM**, **1950s B&W TV**, **Green Phosphor**, **Late-Night Anime**, **16mm Kodak Film**, **70s Grindhouse**, **Neon Synthwave**, **Amber Terminal**, **Super 8 Home Video**, and **2000s Anime TV**.
- **Filter controls everywhere.** Switch presets from the **TV icon** button, **Picture and Playback Settings → CRT Filter** (with a **0%–100%** **Intensity** slider, defaulting to **85%**), **View → Retro TV Filter**, or press **⌘⇧T** to toggle the filter on/off.
- **CLI flags for `ani-cli` and scripting.** Framecut now accepts `--referrer`, `--sub-file` (auto-loaded via `sub-add` once playback starts), `--title`, and a positional stream URL or local file path.

## Download and install

On an Apple silicon Mac, install IINA in Applications for the libmpv playback engine. Download **Framecut-v1.3.0-macOS-arm64.zip** from the assets below, unzip it, and drag **Framecut.app** into Applications. If upgrading, quit the old copy before replacing it.

The release is ad-hoc signed and has no Apple notarization. The [README](https://github.com/ayushraj300305/framecut#download-and-install) covers first launch, fullscreen, and building from source.
