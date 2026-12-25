# Changelog

## 1.1.3

- The name of the video at the top of the window has a thin dark outline and a soft shadow, so it can be
  read over a bright scene.

## 1.1.2

- A click on an empty place of the video controls or the playlist does nothing. It used to pass through to the
  video and pause it or play it on.

## 1.1.1

- A click on the video controls, the seek bar among them, no longer pauses the video now and then.
- Clicking and dragging the seek bar is smoother: a click is one seek instead of two, and on a long film it lands
  on the nearest keyframe, at once, instead of holding the picture for up to a second to find the exact frame.
- `←` and `→` jump by the same step whether the video plays or is paused. `⌥←` and `⌥→` step one frame, in
  both.

## 1.1.0

- **Dialogue Boost** for films whose speech is quiet and whose shots and explosions are not, watched at night
  with the volume low. `D`, or the button with a speaking head in the video controls, turns it on. Its panel
  sets how far the voice is raised over music and effects and how much loud and quiet are evened out, and
  every change is heard at once, with no pause in the sound. In 5.1 and 7.1 it raises the channel the voices
  are in; in stereo, the middle of the picture. It belongs to the window and stays on from file to file.

## 1.0.0

Pixix now plays video and music and records the screen. Pictures, videos and music each have a player of their
own. The picture viewer is as it was and opens as fast.

- **A video player that plays anything.** It plays MKV, WebM, AVI, MP4 and MOV, and HEVC with either the
  `hvc1` or the `hev1` tag, through FFmpeg and libmpv. The window is sized to the video and its controls hide
  while it plays. It has the keys of Media Player Classic, full screen, audio tracks and subtitles, and saves a
  frame as a picture (`⌥⌘S`). A right click on the picture has the tracks, Save Frame, Convert and the rest.
- **Audio and subtitle languages.** Settings › General › Playback sets the languages a video starts with. The
  subtitles button names the sound and the subtitles that are on, also the names some MP4 files keep where
  other players miss them.
- **Arrows by a share of the film.** `←` and `→` jump 1% of the length, or what Settings › General ›
  Playback says (2, 5 or 10%, or 5 to 30 seconds), and step one frame while the video is paused.
- Subtitles rise above the controls while they are up.
- **Picture in Picture.** `⌃⌘P` or a button in the controls shrinks the player to a small window that floats
  over every app and every space, with a seek bar that can be dragged. It remembers where it was put.
- **Playback works as in Media Player Classic.** A file plays alone, and Next and Previous step through its
  folder. Files in the playlist play one after another, with repeat all, repeat one or shuffle. A playlist
  holds videos or music, never both.
- **An audio player.** It is a small window with the cover, the tags and the format, and the playlist folds out
  under it. Pixix shows in Control Center as playing, and the media keys and headphone buttons control it.
- **The players run in a process of their own.** A file that crashes a decoder leaves the editor and the
  picture windows alone, and the player starts again.
- **Converting video and sound.** In a player, `⇧⌘E` is Convert:
  - to MP4 (H.264 or HEVC), WebM, ProRes or a GIF;
  - into an MP4 or MKV without re-encoding, which turns `hev1` HEVC into the `hvc1` that QuickTime and Photos
    play;
  - just the sound, as MP3, AAC, Apple Lossless, FLAC, WAV or Opus, or copied out as it is.

  It converts the whole file or a part of it, shows progress, and a stopped conversion leaves no file behind.
- **Screen recording.** Select a part of the screen as for a screenshot, press record and choose the sound:
  the Mac's, the microphone, both or neither. A red frame marks what is being recorded, with the time and a
  Stop button beside it; neither shows in the video. With both sounds the video gets three sound tracks: the
  two mixed, which players play, then each on its own for editing. The recording lands in the screenshots
  folder and opens in the video player.
- **Settings › Default App** can now make Pixix the app for videos and for music.
- The screenshot and color picker shortcuts work while a menu of Pixix is open, and the menu is in the
  picture. Before, the press waited until the menu closed.
- **Pixix is now under the GNU GPL, version 3,** because the FFmpeg it carries is built with GPL parts.
  Versions up to 0.5.0 stay under the MIT License.
- The app is about 40 MB instead of 7, because it now carries the media libraries.

## 0.5.0

- **Pixix no longer holds on to memory.** Pictures that had been looked at stayed decoded in memory for as long
  as the process lived, up to several gigabytes, and with the menu bar icon on it can live for days. Now the
  cache holds a few pictures around the current one, is emptied when the windows that wanted them close, and
  gives everything back when macOS runs short of memory. Leafing through a dozen 30 MP photos used to leave
  5.6 GB behind; now it is about 300 MB with one window still open.
- **Every picture is in memory once.** Core Graphics and Core Animation each kept a copy of every large picture
  shown, which stayed after the picture was gone. Full-size pictures now come straight from ImageIO, and photos
  with an EXIF rotation are turned without drawing them, so neither copy is made.
- **Flipping through large photos no longer stutters.** Putting a full-size picture on screen held the window
  up for 120–240 ms on a 30 MP photo; it now takes 15–40 ms, and nothing for a rotated one.
- Editing and saving take the picture the window already shows instead of decoding the file again.

## 0.4.2

- **The mouse wheel scrolls in the editor.** It used to zoom there as in the viewer, which left no way to move
  a zoomed picture with a mouse. Now the wheel scrolls (`⇧` sideways), `⌘` or `⌥` with the wheel zooms, and
  the middle button drags the picture, as Space does.
- **`⌘Z` takes back the crop frame.** Moving or resizing the frame, a run of arrow presses and Escape are each
  a step that `⌘Z` undoes before the document's own history.
- **An unapplied crop is no longer lost.** Done, closing the window and quitting ask first and offer Crop and
  Save; switching tools, rotating, flipping, resizing and saving apply the frame, and `⌘Z` undoes that.
- Inside the crop frame the cursor is four arrows, not the hand that means moving the picture; the handles
  show resize cursors. The Move tool shows the same four arrows over what a drag will move.
- **Saving is safer.** A change made while ⌘S is still writing a slow format stays unsaved. Save As with a
  smaller size is a copy: the full-size edit stays open and unsaved instead of being taken for saved. A pasted
  picture or a screenshot asks where to go instead of landing in Pictures. Cancelling the location panel goes
  back to the dialog with its settings, and Save As from the close prompt finishes closing once it is saved.
- **Quitting** with unsaved edits asks window by window and closes nothing until every answer is in.
- **Rotating a file can be undone** to the very bytes it had, also in formats that have to be encoded again.
  Copy to Folder can be undone, and every file action can be redone.
- **Screenshots:** `⌘Z` also takes back moving or resizing the selection, in the order things were done.
  With markup on the screen, `Esc` needs a second press, and first closes an open popup.
- `⌘Z` in a text field of the panels undoes the typing there, not the picture. Typing on the canvas is undone
  a word at a time. A click with the text tool that types nothing leaves no "Text" layer behind.
- A plain click inside a selection with the Move tool no longer cuts the pixels onto a layer of their own;
  only a drag does, and only inside the selected shape.
- Numbers typed into Resize, Canvas Size and Export count even when the button is clicked without pressing
  Return first.
- `⌘C` in the editor with nothing selected copies the whole picture, text and arrows included.
- Single-key shortcuts (tools, `F`, `[`, `]`) work on a Russian or any other non-Latin layout.
- A screenshot that cannot be saved is put on the clipboard instead of being lost.
- A window cannot trash, rename, move or turn a file another window is editing.

## 0.4.1

- **Crop trims by the pixel.** An edge of the crop frame no longer sticks to the border of the picture: it can be
  pulled a pixel or two in, to cut off a scroll bar or a thin frame, and snaps to the border only when it
  overshoots it. A handle no longer jumps to the pointer when grabbed a little off. The arrow keys move the
  edge or corner dragged last by a pixel, ten with Shift.

## 0.4.0

- **Color picker.** Switched on in Settings, with a shortcut of its own (`⇧⌘1`, or one of your choosing): the
  screen freezes and a magnifier follows the pointer, showing the pixels around it enlarged and the color of
  the one in the middle written out. The arrow keys move by a single pixel.
- **A click copies the color** in the notation you chose, or **opens a small window** with every value and a
  button to copy each; Settings says which, and a click with `⌥` held does the other.
- **Six notations:** HEX, RGB, RGB as fractions of one (`0.102, 0.169, 0.235`, for Swift and shaders), HSL,
  HSB and OKLCH (`oklch(28.3% 0.039 249.3)`, for newer style sheets). Settings chooses which are shown, and
  can write HEX without its `#`. The values are sRGB, whatever the display.
- Screenshots and the color picker are switched on separately; either keeps Pixix in the menu bar.
- Settings is laid out in three pages: General, Screenshots and Color Picker.
- **Stays in the menu bar next to utilities that quit apps.** A utility that quits an app when its last window
  closes, such as DockDoor with that option on, used to take Pixix out of the menu bar a second after any of
  its windows closed, shortcuts and all. Pixix now turns such a request down while screenshots or the color
  picker are on. Quit from its own menu, from the Dock or at logout works as before.

## 0.3.0

- **Screenshots.** Switched on in Settings, Pixix takes screenshots: press the shortcut (`⇧⌘2`, or one of your
  choosing), drag over a part of the screen, and copy or save it. A click takes a window, `⌘A` the display.
- **Size and proportions.** The selection shows its size in pixels. It can be held to 16 : 9 and other
  proportions, given a ready-made size, or have its width and height typed in.
- **Markup on the spot.** A small panel beside the selection draws arrows, lines, shapes, text, numbered badges
  and a highlighter, and pixelates or blurs what should not be seen, without opening a window. One click sends
  the result to the full editor with every mark still an editable layer.
- **The shortcut is yours to choose.** Settings records any key with `⌘`, `⌥` or `⌃`, or a function key,
  including the ones macOS uses for its own screenshots, and says when macOS still holds the one you picked.
- **Copy the text** in a selection with `⇧⌘C`.
- **In the menu bar.** With screenshots on, Pixix leaves the Dock when its last window closes but stays behind
  a menu bar icon, and can start at login. With the option off, closing the last window quits as before.
- An editor window on a pasted picture or a screenshot is titled "Untitled" and shows its size.

## 0.2.0

- **Several windows.** Each picture opened from Finder gets a window of its own, and `⌥⌘N` opens another
  window on the same picture. Settings can go back to one shared window.
- **Folders.** Opening a folder, or dropping one on the window, browses the pictures in it.
- **Live Text.** Text in a picture can be selected and copied; `⇧⌘T` turns it off.
- **File commands.** Rename (`F2`), Duplicate, Copy to Folder and Move to Folder, all undoable, and a
  right-click menu on the picture.
- **Info** shows a histogram, and a picture with a location gets an Open in Maps button.
- **Typing on the canvas.** Text is typed where it stands instead of in the side panel.
- **New markup.** Speech bubbles, numbered badges that count up by themselves, a spotlight that darkens
  everything around an area, and shadows for text and shapes.
- **Select Subject and Remove Background** find what the picture is of.
- **Add Image Below** and **Add Image to the Right** extend the canvas and put a picture there in one step.
- **Layers** can be renamed, reordered by dragging, and show a small picture of themselves.
- **Straighten** shrinks the crop frame so that no corner is left empty.
- **Save** leaves the file as it was in the Trash the first time it overwrites it in a session.

## 0.1.1

- The side buttons of a mouse browse the folder: the first goes to the next image, the second to the previous one.
- The mouse wheel zooms while the pointer is over the picture and browses everywhere else: over the
  background, the arrows and the thumbnail strip. A sideways wheel always browses.
- Wheel zoom is much gentler. One notch is one fixed step whatever the speed of the wheel
  (50 → 60 → 70 … 100 → 120 instead of 50 → 86 → 149), and zooming out stops at the fitted size on the way.

## 0.1.0

The first release.

- **Viewer.** Opens fast and quits when its window closes, so nothing lingers in the Dock. Browses the
  folder with on-screen arrows, the keyboard and a two-finger swipe. Zoom, pan, full screen, animated GIF,
  WebP and APNG, rotation without re-encoding, move to Trash with undo, file info, thumbnail strip, slideshow.
- **Export.** One dialog for format, size, quality and a file-size limit, with the resulting size shown
  live. Presets, and Export Again to repeat the last export in one keystroke. Writes JPEG, PNG, WebP, HEIC,
  AVIF, TIFF, GIF and BMP; converts animations between GIF, WebP and APNG.
- **Editor.** Layers with blend modes; crop with fixed ratios, straightening and canvas extension; text,
  arrows, shapes, blur and pixelate areas that stay editable; brush, pencil, eraser, clone stamp, paint
  bucket, gradient; rectangle, ellipse, lasso and magic wand selections; adjustment sliders, filters, and 38
  adjustments and effects with live preview; a history panel; `.pixix` projects that keep the layers.

Requires macOS 26 or later on Apple Silicon. The app is not notarized; see the README for how to open it.
