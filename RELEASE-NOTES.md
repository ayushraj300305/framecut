# Framecut 1.1.0

I got tired of a black strip sitting across the top of movies on my MacBook Air. There are real pixels on either side of the notch, and I wanted fullscreen to use them. Framecut uses a borderless AppKit window the size of the full display and renders the movie edge to edge with libmpv.

## What’s new

- **Seek previews.** Hover or drag the timeline to see a thumbnail and timestamp, then release to jump to the scene.
- **VideoToolbox and HDR.** Automatic hardware decoding now has a software-only option. Automatic HDR uses extended dynamic range for compatible video and displays, with SDR tone mapping available.
- **Picture controls.** Adjust brightness, contrast, and saturation while watching.
- **Audio and subtitle sync.** Shift audio and subtitles independently in ±0.1-second steps. Subtitle size and vertical position are adjustable too.
- **Volume and sleep.** Click or drag to set volume. Framecut keeps the Mac and display awake during active video playback and releases the sleep hold when you pause or finish.

## Download and install

Install IINA in Applications for the libmpv playback engine. On an Apple silicon Mac, download **Framecut-v1.1.0-macOS-arm64.zip** from the assets below, unzip it, and move **Framecut.app** to Applications. If upgrading, quit the previous version first.

The app is ad-hoc signed and has no Apple notarization. The [README](https://github.com/ayushraj300305/framecut#download-and-install) covers first launch, building from source, and using both fullscreen modes.
