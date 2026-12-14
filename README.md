# Pixix

Pictures, video, music and the screen on a Mac, in one small app:

- **Viewer.** Opens a picture instantly and flips through its folder like Windows 11 Photos. Reads everything
  macOS can decode, RAW, PSD and JPEG XL included.
- **Editor.** Layers, text, shapes, arrows, blur and pixelation, like Paint.NET. Converts and resizes in one
  dialog.
- **Video player.** Plays MKV, WebM, AVI, MP4, HEVC and the rest through FFmpeg and libmpv, with audio and
  subtitle tracks, frame stepping, a playlist and Picture in Picture.
- **Music player.** FLAC, Opus, MP3 and anything else, with covers, the media keys and Now Playing.
- **Converter.** Turns a video or a song into another format from the player.
- **Screenshots and screen recording.** Select a part of the screen, mark it up on the spot, copy, save or
  record it as a video with sound.
- **Color picker.** Picks a color from anywhere on the screen, under a magnifier, in any notation.

Free and open source under the GNU GPL.

![Pixix showing a picture](docs/screenshots/viewer.jpg)

## Install

Requires macOS 26 or later on Apple Silicon.

Paste this into Terminal. It downloads the latest release into Applications, clears the flag that makes macOS
refuse apps from the internet, and opens Pixix:

```sh
curl -L https://github.com/fedorananin/Pixix/releases/latest/download/Pixix.zip -o /tmp/Pixix.zip \
  && rm -rf /Applications/Pixix.app \
  && ditto -x -k /tmp/Pixix.zip /Applications \
  && xattr -dr com.apple.quarantine /Applications/Pixix.app \
  && open /Applications/Pixix.app
```

Or by hand:

1. Download `Pixix.zip` from the [latest release](https://github.com/fedorananin/Pixix/releases/latest) and
   unpack it.
2. Move `Pixix.app` to the Applications folder.
3. Run this once in Terminal, otherwise macOS says the app cannot be verified and will not open it:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Pixix.app
   ```

4. Open Pixix.

The command is needed because Pixix is not notarized by Apple: notarization requires a paid developer account,
and this is a free hobby project. The command only removes the "downloaded from the internet" mark from this one
app. If you would rather not use Terminal, try to open the app once, then go to **System Settings › Privacy &
Security** and press **Open Anyway**.

To make Pixix open your pictures by default, go to **Pixix › Settings** and press **Open Images with Pixix**.
**Restore Previous Apps** in the same place hands the types back; macOS asks you to confirm each file type
separately, so expect a dialog per type. For a single type it is quicker to select such a file in Finder,
choose **File › Get Info**, pick the app under **Open With** and press **Change All**.

## Viewing

| Action | How |
|---|---|
| Next, previous image | `←` `→`, the on-screen arrows, a two-finger horizontal swipe, the side buttons of a mouse, the mouse wheel anywhere off the picture, a sideways wheel |
| First, last image | `Home`, `End` |
| Zoom | Pinch, the mouse wheel over the picture, `+` `−`, `⌘+` `⌘−` |
| Fit, actual size | Double click, `0` / `1`, `⌘0` / `⌘1` |
| Pan a zoomed image | Drag, or two fingers |
| Full screen | `F` |
| Play or pause an animation | `Space`; `,` and `.` step frame by frame |
| Rotate the file | `⌘R`, `⌘L`; `⌘Z` gives back the file exactly as it was |
| Move to Trash | `⌘⌫` or `Delete`; `⌘Z` brings it back |
| Rename | `F2` |
| Duplicate, copy to a folder, move to a folder | `⇧⌘D`, `⌃⌘C`, `⌃⌘M`; all can be undone |
| Select and copy text in the picture | Drag over it, then `⌘C`. **View › Live Text** (`⇧⌘T`) turns this on and off |
| Info, with a histogram and a link to the place in Maps | `⌘I` |
| Another window on the same picture | `⌥⌘N` |
| Thumbnail strip | `⌥⌘T` |
| Slideshow | `⇧⌘↩` |

Opening one file browses its whole folder. Opening several browses just those. Opening or dropping a folder
browses the pictures in it. Each picture opened from Finder gets a window of its own; **Settings** can make
them share one instead. A right click on the picture brings up the commands for the file.

## Playing video

![The Pixix video player with subtitles above the controls](docs/screenshots/video.jpg)

Pictures, videos and music each have a player of their own. The picture viewer never shows a video, and a video
never lands in a playlist of pictures. A video opens in its own window, sized to the video, with the controls
floating over the bottom edge and hiding while it plays. It plays what FFmpeg reads, which is nearly everything:
MKV, WebM, AVI, MP4, MOV, MPEG-TS, FLV, WMV, with H.264, HEVC, AV1, VP9 and the older codecs, decoded by the
hardware where the Mac can. Subtitles inside the file and next to it are picked up; others can be added from
the subtitles button.

The subtitles button says which sound and which subtitles are on, by the names the file gives them, and a note
in the window names the track each time it changes. **Settings › General › Playback** sets the languages a video
starts with: the sound, and the subtitles or none. Subtitles in the chosen language stay off when the sound is
already in it, unless that is switched on too. A file without the language plays what it chose itself. While
the controls are up, the subtitles rise above them.

**Dialogue Boost** (`D`, or the button with a speaking head in the controls) is for films whose speech is quiet
and whose shots and explosions are not, watched at night with the volume low. It raises the voices over the rest
and evens out loud and quiet, and its panel has a slider for each: **Voice** and **Even Out Loudness**. In a 5.1
or 7.1 track the voices have a channel of their own, and that channel is raised; in stereo, the middle of the
picture, where voices are mixed. Every change is heard at once, with no pause in the sound. The boost belongs to
the window: it stays on from one file to the next and starts off in a new window.

A right click on the picture offers the audio track, the subtitles, Dialogue Boost, Picture in Picture, full screen, the
playlist, Save Frame, Convert and Show in Finder. **Picture in Picture** (`⌃⌘P`, or its button in the
controls) shrinks the window to a small player that floats over every app, every space and full-screen apps,
with the seek bar, play and pause, and the keys still working. Drag it anywhere and resize it; it comes back to the
same place next time. A double click, `⌃⌘P` or its button returns the full window.

| Action | How |
|---|---|
| Play, pause | `Space`, a click on the picture |
| Back, forward | `←` `→`: 1% of the length (Settings › General › Playback makes it 2, 5 or 10%, or 5 to 30 seconds); with `⇧`, 30 seconds; sideways on the trackpad |
| Volume | `↑` `↓`, the mouse wheel, up and down on the trackpad |
| Mute | `M` |
| Dialogue Boost | `D` |
| Frame by frame | `⌥←` `⌥→`, or `,` `.`, playing or paused; a step while playing stops on that frame |
| Slower, faster, normal speed | `[` `]` `0` |
| Previous, next file | `Page Up` `Page Down`, the buttons next to Play |
| Back to the start | `Home` |
| Full screen | `F`, a double click; `Esc` leaves it |
| Playlist | `⌥⌘P`; `⌥⌘O` adds files to it |
| Save the frame as a picture | `⌥⌘S` |
| Picture in Picture | `⌃⌘P` |
| Convert | `⇧⌘E`, or the ⇄ button |

Playback works like Media Player Classic. Opening a file plays just that file, and Next and Previous step
through the other videos in its folder. Files put in the playlist (with **+**, `⌥⌘O`, or by dropping them on the
window with `⌥` held) play one after another, and then Next and Previous move within the playlist. The playlist
repeats all, repeats one, or shuffles. A plain drop on the window plays what was dropped.

The player runs in a process of its own, `PixixPlayer`. A video that crashes the decoder takes only that process
down; Pixix starts it again and the editor and the picture windows never notice. **Settings › Default App › Open
Videos with Pixix** makes Pixix the app for video files.

## Playing music

Music plays in a small window of its own: the cover, the title, artist and album from the tags, the format, and
the controls. The cover is the picture inside the file, or a `cover.jpg` or `folder.jpg` beside it. It plays MP3,
AAC, ALAC, FLAC, WAV, AIFF, Opus, Vorbis, WMA, Monkey's Audio, WavPack, DSD and the rest of what FFmpeg reads.

The keys are those of the video player, and the playlist works the same way: opening a song plays that song,
Next and Previous step through its folder, and songs put in the playlist (`⌥⌘P` unfolds it under the controls)
play one after another, repeated or shuffled. Opening several songs at once, or a folder of them, puts
them in the playlist.

Pixix shows in Control Center as playing, and the media keys and headphone buttons play, pause and skip.
**Settings › Default App › Open Music with Pixix** makes Pixix the app for audio files.

## Converting video and sound

`⇧⌘E` in a player is **Convert**, also in **File**, in the right-click menu and behind the ⇄ button of the
video player: MP4 (H.264 or HEVC), WebM, ProRes, an animated GIF, or the sound alone as MP3,
AAC, Apple Lossless, FLAC, WAV or Opus, from the whole file or a part of it. **MP4 — without re-encoding** puts
the same streams in an MP4 in seconds; an HEVC video that QuickTime and Photos refuse because of its `hev1` tag
comes out as one they play. **Sound as it is** takes the sound out of a video without touching it. The result
goes next to the original, and the conversion can be stopped at any point without leaving a half-written file.

## Saving and converting

| Command | Shortcut | What it does |
|---|---|---|
| Save | `⌘S` | Overwrites the file being edited, in its own format. The first Save of a session leaves the file as it was in the Trash |
| Save As… | `⇧⌘S` | Saves a copy; the original is untouched. Editing goes on in the copy, unless it was made smaller |
| Save as Pixix Project… | `⌥⇧⌘S` | Saves a `.pixix` project that keeps the layers |
| Export… | `⇧⌘E` | Format, size, quality, with the resulting file size shown live |
| Export Again | `⌘E` | Repeats the last export next to the original, no questions |

Formats written: JPEG, PNG, WebP, HEIC, AVIF, TIFF, GIF, BMP. Animated GIF, WebP and APNG convert into each
other with all frames. Everything macOS can decode is read, including RAW, PSD and JPEG XL.

## Editing

![The Pixix editor with layers, text, an arrow and a pixelated area](docs/screenshots/editor.jpg)

Press **Edit** (`⌘↩`). The left strip holds the tools, the right panel their options, the layer's properties,
adjustment sliders, the layer list and the history.

- **Crop** (`C`): free or fixed ratio, straighten, and drag the frame past the edge to extend the canvas. The arrow keys move the edge or corner dragged last by a pixel (ten with Shift), for trimming a border or a scroll bar. `⌘Z` takes back a move of the frame. `Return` applies the crop; so do switching to another tool and saving, and **Done** asks before it lets an unapplied frame go.
- **Markup**: arrow (`A`), line, rectangle (`R`), ellipse (`U`), pen (`P`), highlighter (`H`), text (`T`),
  speech bubble (`Y`), numbered badge (`Q`), blur area (`J`), pixelate area (`K`), spotlight (`Z`), which
  darkens everything around an area. These stay editable objects until rasterized, and text and shapes can
  cast a shadow.
- **Text** is typed straight onto the picture: click with the text tool and type; click text that is already
  there to change it. Each click of the badge tool adds the next number.
- **Painting**: brush (`B`), pencil (`N`), eraser (`E`), clone stamp (`S`), paint bucket (`G`), gradient (`D`),
  color picker (`I`).
- **Selections**: rectangle (`M`), ellipse (`O`), lasso (`L`), magic wand (`W`). Shift adds, Option subtracts.
  **Edit › Select Subject** (`⇧⌘A`) selects what the picture is of, and **Layer › Remove Background** leaves
  only that.
- **Layers**: drop or paste a picture to add it as a layer; move, resize and rotate it with the Move tool (`V`).
  **Layer › Add Image Below** (`⌥⌘B`) and **Add Image to the Right** extend the canvas and put a picture there,
  scaled to fit. In the layer list, drag a layer onto another to reorder and double-click a name to change it.
- **Image**, **Adjustments** and **Effects** menus: resize, canvas size, rotate, flip, levels, curves, blurs,
  noise, distortions and more, each with a live preview.

The mouse wheel scrolls while editing (`⇧` for sideways), and zooms with `⌘` or `⌥` held. Hold `Space` or the middle mouse button to drag the picture. `X` swaps the two colors. `[` and `]` change the brush size.

## Screenshots

Off by default. Turn on **Settings › Screenshots › Take screenshots with Pixix**, and allow Pixix under
Privacy & Security › Screen & System Audio Recording when macOS asks. Pixix then keeps an icon in the menu bar
and stays there after its windows are closed, without a Dock icon, so the shortcut works at any time.

To change the shortcut, click it in Settings and press the new one: a key with `⌘`, `⌥` or `⌃`, or a function
key. `Esc` keeps the old one and `Delete` removes it.

Press the shortcut (`⇧⌘2` unless you chose another) and the screen freezes:

| To | Do this |
|---|---|
| Select an area | Drag. The size in pixels is shown at its corner |
| Take a window, or the whole display | Click the window; click the desktop or press `⌘A` |
| Adjust the selection | Drag its corners and edges; arrow keys move it by a pixel, ten with `⇧` |
| Hold it to proportions, or give it an exact size | The `≡` menu in the size label; or type over the numbers |
| See what a button does | Hold the pointer over it |
| Mark it up | The panel beside it: arrow, line, pen, highlighter, rectangle, ellipse, pixelate, blur, text, numbered badges, color and line width. A button with a corner holds more tools: click it again |
| Move what you drew, or the selection itself | The pointer tool (`V`): drag the markup, or drag bare screen |
| Copy | `⌘C` or `Return` |
| Save | `⌘S` saves to the folder chosen in Settings (`~/Pictures/Screenshots`); `⇧⌘S` asks where |
| Copy the text in the selection | `⇧⌘C` |
| Continue in the full editor | `⌘E`. The markup arrives as layers, still editable |
| Undo | `⌘Z` takes back markup and changes of the selection alike, in the order they were made |
| Back out | `Esc` or a right click. With markup on the screen a right click does nothing and `Esc` has to be pressed twice |

The proportions, the tool, the color and the line width are remembered for the next screenshot. **Start Pixix
at login** in Settings keeps the shortcut working after a restart. `⌘Q` quits Pixix entirely, shortcut
included. macOS keeps its own `⇧⌘3`, `⇧⌘4` and `⇧⌘5` and acts on them before any app can; to give one of them
to Pixix, switch it off in System Settings › Keyboard › Keyboard Shortcuts › Screenshots. Settings says so when
the shortcut you chose is one macOS still uses.

Releases are signed ad hoc, so macOS may ask for the Screen Recording permission again after an update.

Utilities that quit an app when its last window closes, such as DockDoor with that option on, do not take
Pixix out of the menu bar: while screenshots or the color picker are on, Pixix turns their request down.

### Recording the screen

Select a part of the screen as for a screenshot and press the record button, the first one in the panel under
the selection. The panel then asks what sound to record: **Mac Sound**, **Microphone**, both or neither; it
remembers the choice for next time. **Record** (or `Return`) starts. The overlay goes and the live screen inside
the frame is recorded, pointer and clicks included. A red frame marks the part being recorded, and a small panel
beside it shows the time and a **Stop** button; neither appears in the video. The menu bar icon and the
screenshot shortcut stop the recording too. The video lands in the screenshots folder as
`Screen Recording <date>.mp4` and opens in the video player, where `⇧⌘E` trims it or turns it into a GIF.

With both sounds the video has three sound tracks: the two mixed, which is what every player plays, then the
Mac's sound and the microphone each on its own, for a video editor that wants to treat the voice apart. With one
sound there is one track. **Settings › Screenshots › Screen Recording** chooses H.264 or HEVC and whether clicks
show. Markup cannot be recorded: a selection with markup on it says so instead.

## Color picker

Off by default, and separate from screenshots: turn on **Settings › Color Picker › Pick colors from the screen
with Pixix**. It needs the same Screen Recording permission, and keeps Pixix in the menu bar the same way. The
shortcut is `⇧⌘1` unless you record another.

Press the shortcut and the screen freezes. A magnifier follows the pointer: the pixels around it enlarged, the
one in the middle framed, and its color written underneath as HEX, RGB and HSL.

| To | Do this |
|---|---|
| Take the color | Click, or press `Return` |
| Hit an exact pixel | The arrow keys move by one pixel, ten with `⇧` |
| Do the other thing with it | Click with `⌥` held |
| Back out | `Esc` or a right click |

What a click does is chosen in Settings. **Copies the color** puts one value on the clipboard, in the notation
picked under **Copy as**. **Opens a window with its values** shows the color in a small floating window with
every notation and a button to copy each; **Pick Another** there picks again into the same window.

| Notation | Copied as |
|---|---|
| HEX | `#1A2B3C`, or `1A2B3C` with **Write HEX without the #** |
| RGB | `rgb(26, 43, 60)` |
| RGB 0–1 | `0.102, 0.169, 0.235`, the fractions Swift, Core Graphics and shaders take |
| HSL | `hsl(210, 40%, 17%)` |
| HSB | `hsb(210, 57%, 24%)` |
| OKLCH | `oklch(28.3% 0.039 249.3)` |

**Show** in Settings chooses which of them appear, in the magnifier and in the window alike; HEX, RGB and HSL
do at first. The values are sRGB whatever the display is, so a color picked from a web page reads as the page
wrote it.

## Building from source

You need macOS 26 or later with Xcode 27 or its Command Line Tools (Swift 6.4), python3 and a network
connection. Xcode itself is optional.

```sh
git clone https://github.com/fedorananin/Pixix.git
cd Pixix
Scripts/build-app.sh             # build ~/Library/Caches/Pixix/dist/Pixix.app
Scripts/build-app.sh --install   # also copy it to /Applications and make it the default image viewer
Scripts/run.sh photo.jpg         # build, then open a picture
swift test --scratch-path ~/Library/Caches/Pixix/build
```

The first build also builds the media libraries with `Scripts/build-media.sh`: FFmpeg 9.1 and libmpv 0.42
with what they need, from pinned source archives whose hashes are checked. That takes about a quarter of an
hour and happens again only when the script changes. Everything it downloads and builds stays in
`~/Library/Caches/Pixix/media`; nothing is installed on the machine.

An app you build yourself needs no `xattr` command. `--install` also makes Pixix the default app for every
image type it reads and remembers the apps that had them; add `--keep-defaults` to skip that.
`Pixix --restore-default` undoes it, with one macOS confirmation dialog per file type.

The script signs with the certificate named in `PIXIX_SIGN_IDENTITY`, or one called `Local Dev` if your
keychain has it, or ad hoc otherwise. With an ad hoc signature macOS asks for folder access again after every
rebuild; a self-signed code signing certificate avoids that. Build output never lands in the project folder.

Every push is built and tested by [GitHub Actions](.github/workflows/build.yml). Pushing a tag such as `v0.1.0`
publishes a release with `Pixix.zip` attached.

### Layout

```
Sources/CWebP/        vendored libwebp 1.6.0, used only to write WebP
Sources/PixixCodec/   reading, writing, metadata, export
Sources/PixixEngine/  document, layers, selection, history, rendering, painting
Sources/PixixMedia/   what the players share with their process: media kinds, the play queue, the messages
Sources/PixixPlayerService/  the player process, which runs libmpv and hands frames back as IOSurfaces
Sources/CPlayer/      the libmpv headers, and the C side that loads it and sets up OpenGL
Sources/Pixix/        the app: viewer, players, editor, export dialog, screenshots, color picker
Tests/                Swift Testing suites for the codec, the engine and the play queue
Resources/            Info.plist and the icon
Scripts/              build-app.sh, build-media.sh, run.sh, make-icon.swift, make-sample.swift
```

[PLAN.md](PLAN.md) holds the design and what is and is not done. [AGENTS.md](AGENTS.md) holds the rules for
working on the code, including for AI coding agents.

### Diagnostics

The binary accepts a few switches when run from a terminal:

```sh
APP=~/Library/Caches/Pixix/dist/Pixix.app/Contents/MacOS/Pixix
$APP --make-default                                     # open every supported file type with Pixix
$APP --restore-default                                  # give them back; macOS asks to confirm each type
$APP --timing --quit photo.jpg                          # milliseconds to the first frame
PIXIX_TRACE=1 $APP --timing --quit photo.jpg            # the same, with launch checkpoints
$APP --snapshot out.png photo.jpg                       # a picture of the viewer window
$APP --snapshot out.png --edit --demo meme photo.jpg    # a picture of the editor after a scripted scenario
$APP --snapshot out.png --demo capture photo.jpg        # the screenshot overlay, with the picture standing in for the screen
$APP --snapshot out.png --demo picker photo.jpg         # the color picker's magnifier, on the same stand-in
$APP --snapshot out.png --demo capture-record photo.jpg # a recording of the stand-in, into a captured folder beside it
$APP --snapshot out.png --demo video-smooth movie.mp4   # how many frames reach the window, and how evenly
$APP --snapshot out.png --demo video movie.mkv          # the video player, a few seconds into the file, silent
$APP --snapshot out.png --demo audio song.flac          # the same for the audio player
$APP --background                                       # with screenshots switched on: start in the menu bar, with no window
$APP --snapshot out.png --memory photo.jpg              # also print how much memory the app holds by then
```

The timing and snapshot runs are unattended: the window is kept off the screen, the app does not come to
the front, and it quits without asking about anything.

`swift Scripts/make-sample.swift photo.jpg` draws a sample picture to try these on.

## Author and license

Made by [Fedor Ananin](https://github.com/fedorananin). Source: <https://github.com/fedorananin/Pixix>.

Copyright © 2026 Fedor Ananin. Released under the [GNU General Public License, version 3](LICENSE): use it,
change it and pass it on, as long as what you pass on comes with its source under the same license.
Versions up to 0.5.0 were released under the MIT License and stay under it.
libwebp, bundled in `Sources/CWebP`, is under its own BSD-style license; see `Sources/CWebP/licenses`.
The app carries FFmpeg, libmpv and the libraries they are built with; their licenses are in
`Pixix.app/Contents/Resources/Licenses`, and `Scripts/build-media.sh` says where each source comes from.
