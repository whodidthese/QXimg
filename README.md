English | [繁體中文](README.zh-Hant.md)

# QXimg

A fast macOS image viewer with a workspace for collecting images and light editing: crop, rotate, resize and convert.

Requires macOS 15 or later, on Apple silicon or Intel. The Intel build has not been tested on real hardware.

## Install

1. Download the DMG from the [latest release](https://github.com/whodidthese/QXimg/releases/latest).
2. Open it and drag QXimg to Applications.

The app is signed with a Developer ID and notarized by Apple.

## Features

- **Open images** from Finder's "Open With", by dragging images or folders into the window or onto the Dock icon, with `⌘O`, or by pasting copied files or file paths with `⌘V`. Open one image and you can move through every image in its folder; changes to the folder show up right away.
- **Use it as your default viewer**: in Finder, select an image, choose Get Info, pick QXimg under "Open with", then click Change All.
- **Zoom and pan**: fit to the window, 100%, or anything from 5% to 3200%, by pinching, `⌘`-scrolling, double-clicking or keyboard. From 400% up you see the actual pixels.
- **Animated images**: GIF and APNG play automatically. Pause to step through the frames.
- **Image info**: dimensions, color profile, dates, camera settings and more. For GPS data, it only tells you whether the photo contains a location.
- **File operations**: rename, move to the Trash, show in Finder, and copy the image or its path.
- **Workspace**: choose a folder to collect images in, then press `⌘D` to add a copy of the current image or `⇧⌘D` to move it there.
- **Side panel**: browse the workspace, nearby folders, or the history of what you opened.
- **Grid**: see the whole folder as thumbnails, select several images, and add, move or delete them together.
- **Edit and export**: crop freely or to a fixed ratio, rotate in 90-degree steps, scale down by long side or percentage, and save as JPEG, PNG, HEIC, AVIF or TIFF. Exports leave out camera, date and location data, and keep the color profile. An animated image is exported as the single frame on screen.
- **Input formats**: anything macOS can decode, including JPEG, PNG, HEIC, AVIF, WebP, GIF, TIFF, BMP, PSD and camera RAW. SVG and PDF are not supported.
- **Interface languages**: English, Traditional Chinese, Simplified Chinese and Japanese. QXimg follows the system language by default, and uses English when the system language is none of these. You can override the language in Settings (`⌘,`); the change takes effect after you restart the app.

### Your files are safe

- **Nothing is overwritten.** Edits never change the original; exports are always new files. If the file name is already taken, QXimg adds a number.
- **Nothing is permanently deleted.** Deleting only moves files to the Trash.
- **File operations can be undone.** `⌘Z` reverses renaming, moving to the Trash, adding or moving to the workspace, and exporting.
- **No network access.** QXimg doesn't go online or collect usage data.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| `←` `→` | Previous / next image |
| Home / End | First / last image |
| `0` or `⌘9` | Zoom to fit |
| `1` or `⌘0` | Actual size (100%) |
| `2` | 200% |
| `=` `-` or `⌘+` `⌘-` | Zoom in / out (in the grid, `⌘+` `⌘-` change the thumbnail size) |
| Space | Play / pause an animation |
| `,` `.` | Previous / next frame while paused |
| G | Switch between the grid and a single image |
| Return | Rename |
| `⌘⌫` | Move to Trash |
| `⌘Z` / `⇧⌘Z` | Undo / redo |
| `⌘O` | Open images or a folder |
| `⌘V` | Open from the clipboard |
| `⌘C` / `⌥⌘C` | Copy the image / its path |
| `⇧⌘R` | Show in Finder |
| `⌘D` / `⇧⌘D` | Add a copy to the workspace / move to the workspace |
| `⌘A` | Select all (in the grid) |
| `⌘L` / `⌘R` | Rotate left / right |
| `⌘E` | Export with the suggested file name |
| `⇧⌘S` | Save As… (choose the name and location) |
| `⌘1` | Edit panel |
| `⌘2` / `⌘3` / `⌘4` | Workspace / folders / history |
| `⌘I` | Image info |
| `⌥⌘T` | Filmstrip |
| `⌃⌘F` | Full screen |
| `⌘,` | Settings |

Shortcuts without `⌘` work in the main window when you are not typing text. They go by key position, so they also work while a Chinese input method is active.

## Build from source

You need Xcode 26 or later and [Homebrew](https://brew.sh).

```bash
brew install xcodegen
Scripts/build.sh
```

The app is built to `dist/QXimg.app`, signed for use on your own Mac only.

For tests and everything else, see the [development notes](docs/agents/development.md) (in Traditional Chinese).

## Roadmap

Planned fixes and improvements are in the [roadmap](docs/issues/2026-12-25-roadmap.md) (in Traditional Chinese).

## License

QXimg is released under the [MIT License](LICENSE).
