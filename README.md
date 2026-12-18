<p align="center">
  <img src="media/good-frame-icon-shadow.png" width="160" alt="Good Frame icon">
</p>


# Good Frame

Good Frame is a Mac app for cropping, cutting, speeding, and encoding videos and images with precision.

<img src="media/good-frame-screenshot.png" alt="good-frame-screenshot" style="width:100%;" />

## Install

- **Download:** get the app from [**achrafkassioui.com/good-frame**](https://www.achrafkassioui.com/good-frame).
- Or **build from source:** with Xcode installed, download or clone this repository and double-click `Install.command`.

`Install.command` is a script that builds the source code with Xcode command line tools, puts the build in the user's Application folder, and opens the app. If the app is running, the script asks before quitting it, and cancels if the answer is no.

Requires macOS 15.6 or later.

## Demo & Features

Visit [**achrafkassioui.com/good-frame**](https://www.achrafkassioui.com/good-frame).

## Change Log

### 1.9.3

- Added Quick Look preview of `.goodframe` files in Finder. The preview shows and plays the original non-edited media inside the Good Frame file.

### 1.9.2

- Added an Audio switch, to export a video without sound.

### 1.9.1

- Fixed playback stalling across cuts in some cases with variable framerate videos.

### 1.9

- Added Metadata editing. The original meta data is carried over unless changed.

### 1.8

- Save edits to a file. Good Frame files are packages that appear as a single `.goodframe` file in macOS. The package includes a copy of the original media and the edits in a JSON format.
- The single `code.swift` file was split into multiple files.

### 1.7.6

- Keyframes move only after 3 points of drag, to prevent accidental edits after click.
- Timeline takes the canvas width.

### 1.7.5

- Add and drag a new time keyframe with the same click.

### 1.7.4

- Fixed a faint line around the crop in Preview.

### 1.7.3

- Resize cursor is now maintained until the drag ends.

### 1.7.2

- Resize images and exported video frames, like videos. Image resizing uses smooth bilinear averaging.

### 1.7.1

- Export still works after the original file is renamed, moved, or put in the Trash. If the file was permanently deleted, exporting doesn't start and a message says so.

### 1.7

- Cut a section in a video with the `Skip` option. Skipped sections don't play or export.
- When a keyframe is dragged, the playhead follows it. Turn it off in the Speed menu.
- UI performance improvements.

### 1.6

- Improved UI for speed change.
- Loop playback (⌥⌘L).

### 1.5

- Speed up parts of a video. Split the timeline at any frame and set each section's speed. Audio keeps its pitch.
- Set the output size in pixels, maintaining the crop proportions.
- Export videos as MP4 or MOV.
- New Speed menu. Play and pause with Space.
- Confirmation before quitting during an export.
- New `Install.command` script.

### 1.4

- Extend the frame of videos and images to add space around them.

### 1.3

- Paste video or image into an empty app window.

### 1.2

- Step through videos frame by frame (keyboard: `[` and `]`).
- Export the current video frame as PNG or JPEG, with HDR support.
- Copy images directly from the export window.
- Drag exported files using the proxy icon (title bar file icon).
- Open a new app window fron the Dock menu.
- UI Improvements and new keyboard shortcuts.

### 1.1

- Export windows open centered over the app window that started the export.
