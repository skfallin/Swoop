# Swoop

Native macOS menu-bar app for instant Space switching using a synthetic high-velocity trackpad swipe, with optional custom switch animations.

Swoop is an MIT-licensed fork of [jurplel/InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher).

## Features

- Does not require disabling SIP
- Uses native macOS Spaces
- Free
- Optional custom switch animations

A CLI is provided (`Swoop.app/Contents/MacOS/ISSCli --help`).

## Animations

Selectable in **Settings → General**:

- None (Instant)
- macOS Native Slide
- Fade
- Slide (spring)
- Zoom
- Blur

**Animation Speed**: Relaxed, Normal, Quick, Snappy.

Fade, Slide, and Zoom use a snapshot of the screen and require the Screen Recording permission (requested when you select one; Blur is used until it is granted). Instant, macOS Native Slide, and Blur require only Accessibility. Rapid repeated switches are merged into a single animation.

## Installation

### Downloads

Pre-built disk images (`Swoop-<version>.dmg`) are available on [GitHub Releases](https://github.com/skfallin/Swoop/releases).

### Build from source

```sh
git clone https://github.com/skfallin/Swoop
cd Swoop
./dist/build.sh
open ./build/Swoop.app
```

Optionally set `CODESIGN_IDENTITY` to a stable signing identity so macOS permissions survive rebuilds.

### First launch

Current builds may not be notarized yet. If macOS blocks the app, right-click `Swoop.app` and choose **Open**, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Swoop.app
```

Then grant the Accessibility permission when prompted.

On first launch, Swoop migrates settings from an existing InstantSpaceSwitcher installation. Because the bundle identifier changed (`io.github.skfallin.Swoop`), macOS will ask again for Accessibility (and Screen Recording if used).

## Releasing (maintainers)

Run `./dist/release.sh`. Requires `create-dmg` (`brew install create-dmg`) and the `gh` CLI.

Environment variables:

- `CODESIGN_IDENTITY`: a `"Developer ID Application"` signing identity.
- `NOTARY_PROFILE`: a keychain profile created with `xcrun notarytool store-credentials`. Without it, the build is not notarized.
- `DRAFT=1`: create a draft release.

## Background

*Note from the original author (jurplel):*

When I first bought a high refresh rate monitor, around ~2018, I could tell that the space switching animation was longer because it had scaled with the refresh rate. Because of this, I eventually stopped using spaces altogether, and have been looking for a solution ever since.

The workaround in this project is to create a synthetic trackpad gesture with an artificially high velocity. This effectively skips the animation.

If you work at Apple, and your team owns the space switching animation, please fix this long-standing bug[^1] (and let us disable the animation natively, please).

[^1]: And I know for a fact there is a rdar for this
