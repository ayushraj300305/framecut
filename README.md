# Framecut

Framecut is a native macOS video player for local movies, episodes, and online media links. Its **Edge-to-Edge Fullscreen** mode uses the visible display area on both sides of the camera notch. Framecut has a Liquid Glass interface on macOS 26 and later.

## Download and install

1. Install [IINA](https://iina.io/download/) and place **IINA.app** in **Applications**. Framecut loads IINA’s installed libmpv library. IINA can stay closed while Framecut is playing.
2. Open the [Releases page](https://github.com/ayushraj300305/framecut/releases/latest). Under **Assets**, download **Framecut-macOS-arm64.zip** for an Apple silicon Mac.
3. Unzip the download, drag **Framecut.app** into **Applications**, then open it from Finder.

The release is ad-hoc signed and has no Apple notarization. If macOS blocks it, see [Apple’s instructions for opening an app you trust](https://support.apple.com/en-us/102445). You can also build Framecut from the source below.

## Playback and fullscreen

- Drop a local video onto the window or press **⌘O**. Press **⌘L** for a direct HTTP or HTTPS media link, including compatible streams. Playback depends on the source format and access requirements. DRM-protected streaming services are unsupported.
- Press **⌘⇧F** for edge-to-edge fullscreen, **⌃⌘F** for standard macOS fullscreen, and **Esc** to exit. The physical camera housing covers the center of the top edge.
- Choose the **crop icon → Crop to Aspect Ratio** for a centered crop, including **4:3**, **16:10.4**, **16:10**, **16:9**, and cinema ratios. Use **Custom Crop…** for a pixel rectangle. **Remove Crop** restores the source framing.
- **Fit to Window** keeps the entire selected frame visible. **Fill Window** covers the viewport, detects matching dark borders when it can, and trims the picture as needed. It preserves the picture’s proportions.
- Click or drag the timeline to seek when the source supports seeking. Press **Space** to play or pause, or use **←** and **→** to jump by 10 seconds.
- Use the film, waveform, and captions buttons to switch video, audio, and subtitle tracks. The captions menu also accepts external subtitle files. The speed button changes playback speed.

## Build from source

Use Xcode or the Xcode Command Line Tools with the macOS 27 SDK or newer. The prebuilt release targets Apple silicon. The app targets macOS 13 or later, subject to the requirements of the installed libmpv build. Older macOS versions use a translucent interface.

From the repository root, run:

```sh
./build.sh
open build/Framecut.app
```

The build uses AppKit and compiles without downloading a playback engine. At runtime it looks for IINA in **Applications** first, followed by a compatible Homebrew libmpv installation. The release ZIP contains Framecut and its license notices.

## License

Framecut is released under the [GNU General Public License version 3 or later](LICENSE). The [bundled libmpv API headers](src/mpv) retain their ISC notices. Framecut loads an independently installed copy of libmpv. See [third-party notices](THIRD-PARTY.md) for details.
