# Framecut

Framecut is a native macOS video player for local movies, episodes, and online media links. Its **Edge-to-Edge Fullscreen** mode uses the visible display area on both sides of the camera notch. Framecut has a Liquid Glass interface on macOS 26 and later.

## Why I built it

I was trying to watch a movie on my MacBook Air and fullscreen still left a black strip across the top. There are perfectly good pixels on both sides of the notch. Why am I staring at a black bar when **i paid for the whole goddamn screen**? I wanted to watch my stuff on the Mac I already own, so I built Framecut.

## Download and install

1. Install [IINA](https://iina.io/download/) and place **IINA.app** in **Applications**. Framecut loads IINA’s installed libmpv library. IINA can stay closed while Framecut is playing.
2. Download **Framecut-v1.4.0-macOS-arm64.dmg** for an Apple silicon Mac. A ZIP is also available. [Latest release](https://github.com/ayushraj300305/framecut/releases/latest)
3. Open the DMG and drag **Framecut** into **Applications**. If you downloaded the ZIP, unzip it and drag **Framecut.app** into **Applications**. Quit the previous version before replacing it.

The release is ad-hoc signed and has no Apple notarization. If macOS blocks it, see [Apple’s instructions for opening an app you trust](https://support.apple.com/en-us/102445). You can also build Framecut from the source below.

## Playback and fullscreen

- Drop a local video onto the window or press **⌘O**. Press **⌘L** for a direct HTTP or HTTPS media link, including compatible streams. Playback depends on the source format and access requirements. DRM-protected streaming services are unsupported.
- Press **F** to toggle edge-to-edge fullscreen, **⌃⌘F** for standard macOS fullscreen, and **Esc** to exit. The physical camera housing covers the center of the top edge.
- Press **⌘⇧P** or click the **Picture in Picture** button to open native macOS Picture in Picture with the live video surface and active filters, native play/pause/return controls, and aspect-locked resizing. Framecut falls back to its built-in floating window if `PIP.framework` is unavailable.
- Choose the **crop icon → Crop to Aspect Ratio** for a centered crop, including **4:3**, **16:10.4**, **16:10**, **16:9**, and cinema ratios. Use **Custom Crop…** for a pixel rectangle. **Remove Crop** restores the source framing.
- **Fit to Window** keeps the entire selected frame visible. **Fill Window** covers the viewport, detects matching dark borders when it can, and trims the picture as needed. It preserves the picture’s proportions.
- Click or drag the timeline to seek when the source supports seeking. Press **Space** to play or pause, or use **←** and **→** to jump by 10 seconds.
- Right-click the picture to play or pause. A glass ripple bends the picture briefly on pause and resume. With Reduce Motion enabled, Framecut shows a short fade instead.
- Use **View → Hide On-Screen Controls** or press **⌘⇧H** to hide or restore the playback controls. In fullscreen, moving the pointer within about **1 cm** of either side still hides the cursor and controls temporarily.
- Hover over the timeline or scrub to play a silent preview from that point. Playback continues inside the preview while you hold still. Release the slider to seek the main video. The timestamp still appears if the preview decoder can’t open the source.
- Framecut prevents idle display sleep and idle system sleep during video playback.
- Use the film, waveform, and captions buttons to switch video, audio, and subtitle tracks. The captions menu also accepts external subtitle files. The speed button changes playback speed.
- Open **Audio Tracks → Audio Delay** or **Subtitles → Subtitle Delay** to adjust sync in 0.1-second steps. The subtitles menu also adjusts subtitle size and vertical position.
- Click the **TV icon** (or press **⌘⇧T**) to toggle real-time **Retro TV / CRT / Film shaders** — 14 presets including **80s CRT**, **90s VHS**, **2000s Flat CRT**, **Japanese Retro**, **Arcade / PVM**, **1950s B&W TV**, **Green Phosphor**, **Late-Night Anime**, **16mm Kodak Film**, **70s Grindhouse**, **Neon Synthwave**, **Amber Terminal**, **Super 8 Home Video**, and **2000s Anime TV** — with an adjustable **Intensity** slider in **Picture and Playback Settings** and **View → Retro TV Filter**. Set the filter to **Off** to disable its adjustments.
- Launch from the command line with a stream URL or local path. Framecut accepts `--title`, `--referrer`, `--origin=URL`, `--sub-file`, `--audio-file=PATH_OR_URL`, and `--force-hls` for scripting and player integrations.
- Open **Picture and Playback Settings** to adjust brightness, contrast, and saturation, or switch between VideoToolbox and software decoding. Automatic HDR uses extended dynamic range for PQ and HLG video when the display and renderer support it. **SDR (Tone Map HDR)** is also available.

## How edge-to-edge fullscreen works

Framecut uses an AppKit borderless window sized to the display’s full `NSScreen.frame`. It hides the menu bar and Dock while the mode is active. The app also opts out of the display safe-area compatibility mode so its video surface can reach the top edge beside the camera housing.

The playback engine is **libmpv**, loaded from your installed copy of IINA or a compatible Homebrew installation. Framecut renders its frames into a `CAOpenGLLayer` that fills the window. **Fill Window** uses proportional scaling and can trim detected black bars that are encoded into the movie. Standard macOS fullscreen is available separately.

## Build from source

Use Xcode or the Xcode Command Line Tools with the macOS 27 SDK or newer. The prebuilt release targets Apple silicon. The app targets macOS 13 or later, subject to the requirements of the installed libmpv build. Older macOS versions use a translucent interface.

From the repository root, run:

```sh
./build.sh
open build/Framecut.app
```

The build uses AppKit and compiles without downloading a playback engine. At runtime it looks for IINA in **Applications** first, followed by a compatible Homebrew libmpv installation. The DMG and ZIP both include Framecut and its license notices.

## License

Framecut is released under the [GNU General Public License version 3 or later](LICENSE). The [bundled libmpv API headers](src/mpv) retain their ISC notices. Framecut loads an independently installed copy of libmpv. See [third-party notices](THIRD-PARTY.md) for details.
