# Framecut 1.4.0

Framecut 1.4.0 brings a new Liquid Glass welcome screen, a ripple that moves through the video itself, and a way to hide the playback controls.

## What’s new

- **Liquid Glass welcome screen.** Open files or links from a floating glass panel over an archival photograph of the Big Sur coast.
- **Glass ripple on pause and resume.** A GPU-rendered wave bends the picture and adds subtle highlights and shadows, even on a paused frame. With Reduce Motion enabled, Framecut shows a short fade.
- **Fullscreen with F.** Press **F** to enter edge-to-edge fullscreen or leave fullscreen.
- **Hide On-Screen Controls.** Find the toggle in the **View** menu or press **⌘⇧H** to hide and restore the playback overlays.
- **More options for command-line players.** Framecut accepts an Origin header, a separate audio track, and forced HLS input alongside the existing referrer, title, and subtitle options. These options support integrations such as ani-cli 5.2.

## Install

On an **Apple silicon Mac running macOS 13 or later**, install [IINA](https://iina.io/download/) in **Applications** for the libmpv playback engine. Open **Framecut-v1.4.0-macOS-arm64.dmg** and drag **Framecut** into **Applications**. A ZIP is also available. If upgrading, quit your previous copy first.

This build is ad-hoc signed and has no Apple notarization. If macOS blocks the first launch, see [Apple’s instructions for opening an app you trust](https://support.apple.com/en-us/102445). The [README](https://github.com/ayushraj300305/framecut#download-and-install) also covers installation and building from source.
