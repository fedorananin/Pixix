# Pixix — application plan

An image viewer and editor for macOS. It views photos like Windows 11 Photos, converts in a couple of clicks, and edits with layers at the level of Paint.NET. Built by Fedor Ananin for his own machine, and published as open source at <https://github.com/fedorananin/Pixix> for anyone who wants it.

Status: phases 0–5 are implemented, phase 6 partly, and phases 7 (screenshots), 8 (the color picker), 9 (the video player), 10 (the audio player) and 11 (screen recording) except for what section 12 lists; section 9 has the details. Sections 1–8 describe the design as built.

## 1. Goals and non-goals

Goals, most important first:

1. Opens instantly; closing the window removes it from the Dock.
2. Browsing every image in the folder: on-screen arrows, keyboard, swipe.
3. Conversion and resizing in one dialog with clear settings.
4. Quick edits: crop, aspect ratio, stretch, sliders, arrows, text, blurring and pixelating regions.
5. Layers: stack several images on top of each other, extend the canvas.
6. A full raster editor at the level of Paint.NET.
7. Screenshots: select a part of the screen, mark it up where it is, copy or save. An option, off by default.
8. A color picker for the whole screen: a magnifier under the pointer, the color in every notation. An option of its own, off by default.
9. Players for video and for music that take any format, each separate from the picture viewer and from the other, each with an interface made for what it plays.

Non-goals: photo catalog or library, a media library or playlists mixing pictures, video and music, streaming from the network, cloud, RAW development, plugins, App Store, notarization, Intel Macs, macOS older than 26, 16-bit and HDR editing, localization.

## 2. Facts about the machine (verified 2026-10-06)

| What | Fact | Consequence |
|---|---|---|
| System | macOS 27.0.1, Apple M5, Swift 6.4 | Build target is macOS 26+, arm64 only |
| Xcode | Not installed, only Command Line Tools 27 | Build with SwiftPM and a script, no `.xcodeproj` |
| Building without Xcode | A trial AppKit package built and its Swift Testing tests passed | Xcode is not needed for development |
| Metal without Xcode | No `metal` compiler and no `actool`; a shader compiles from source at runtime | Compile our own shaders at launch, build the icon with `iconutil` |
| Signing | Certificate `Local Dev` (Code Signing, valid until 2046) is marked untrusted, but `codesign` signs with it | The signature is stable across builds, so macOS folder permissions persist |
| Reading formats | ImageIO reads 62 types: JPEG, PNG, HEIC, AVIF, WebP, JPEG XL, GIF, TIFF, BMP, ICO, PSD, RAW | No decoders of our own |
| Animation | ImageIO returns frames and delays for both GIF and animated WebP | Playback needs no third-party library |
| Writing formats | ImageIO writes JPEG, PNG, HEIC, AVIF, GIF, TIFF, BMP, ICO, PSD, PDF. It does not write WebP or JPEG XL | WebP export needs libwebp |
| Project folder | Lives in OneDrive | Sources and git stay there; build caches, intermediates and the built app go outside OneDrive |

## 3. Stack

- **Language:** Swift 6, strict concurrency.
- **Shell:** AppKit — window, menus, mouse and trackpad events. It gives precise control over gestures and the shortest launch time.
- **Editor panels and the export dialog:** SwiftUI inside `NSHostingView`, created only on first entry into the editor. SwiftUI is not loaded on the "open and look" path.
- **Decoding and encoding:** ImageIO.
- **Rendering and effects:** Core Image on Metal, rendered into IOSurfaces that Core Animation displays directly. It provides about 200 ready filters, blend modes and GPU speed. Color management is switched off inside the renderer: pixel values pass through unchanged and the document's color space is attached on output, so blending happens on gamma-encoded values as in Paint.NET.
- **Text and shapes:** Core Text and Core Graphics.
- **Recognition:** Vision for the subject of a picture and VisionKit for Live Text. Both are system frameworks and both run only when asked for, never on the way to the first frame.
- **Third-party code:** libwebp, sources as a SwiftPM C target, used only to write WebP, still and animated. For video and music, libmpv and FFmpeg (section 8.9), built from source by `Scripts/build-media.sh` and carried as dynamic libraries; nothing on the picture path loads them.
- **Build:** SwiftPM plus `Scripts/build-app.sh`, which assembles `Pixix.app`, adds `Info.plist` and the icon, and signs with the `Local Dev` certificate. The icon is drawn by `Scripts/make-icon.swift`.
- **Tests:** Swift Testing for everything that is not UI.
- **View state:** `@Observable` models. The `@State` macro of the macOS 27 SDK needs a compiler plugin that ships only with Xcode.
- **Sandbox:** off. With it the app cannot see sibling files in the folder, and without that there is no browsing.
- **Interface language:** English only.

Rejected: Electron and Tauri (slow start, hundreds of megabytes of memory, weak gestures), pure SwiftUI (no control over scrolling and gestures, slower start), a custom renderer on bare Metal (months of work for what Core Image provides out of the box).

### Build locations

Nothing generated during a build is written inside the project folder.

| What | Where |
|---|---|
| SwiftPM build directory | `~/Library/Caches/Pixix/build` (`--scratch-path`) |
| Assembled, signed app | `~/Library/Caches/Pixix/dist/Pixix.app` |
| Media libraries, their sources and build tools | `~/Library/Caches/Pixix/media` |
| Installed app | `/Applications/Pixix.app`, copied by the build script on request |

## 4. Dock behavior and speed

- `applicationShouldTerminateAfterLastWindowClosed` returns `true`: closing the last window ends the process and the icon goes away.
- Cold start target: first frame within 150 ms for an ordinary JPEG. Measured on this machine: about 160 ms from process creation, for both a 4000 px and a 6000 px JPEG. The very first launch after a build takes a few hundred milliseconds longer while macOS verifies the new signature. Of the 160 ms, roughly 60 are AppKit starting up and 35 are the toolbar; the decode runs in parallel from the first moment the file name is known.
- How: no storyboard or nib, the window is created in code; decoding starts before any interface exists; the first thing shown is a frame downsampled to window size, with full resolution loaded right after; the editor, panels and libwebp are not touched until first use. The players live in another process, started only when a video is opened; the app itself links none of the media libraries.
- Fallback if the cold start turns out to be noticeable: after the window closes, the process stays alive for a few minutes without a Dock icon (activation policy `.accessory`) and opens the next file instantly. Enabled only if measurements call for it, as a setting.
- With screenshots or the color picker switched on (sections 8.7 and 8.8) the process does stay: closing the last window removes the Dock icon and leaves the menu bar icon. The next file opened then needs no launch at all. Linking ScreenCaptureKit, ServiceManagement and Carbon for this made no measurable difference to the cold start (twenty launches of each build, interleaved: the same minimum, medians within the noise).

## 5. Code layout

```
Package.swift
Sources/
  CWebP/          libwebp, C target
  PixixCodec/     reading, writing, metadata, animation, the export pipeline
  PixixEngine/    document, layers, selection, history, rendering, painting
  PixixMedia/     shared by the app and the player process: media kinds, the play queue, the XPC protocol
  PixixPlayerService/  the player process: libmpv, OpenGL, frames into IOSurfaces
  CPlayer/        the libmpv headers; loading libmpv and setting up OpenGL, in C
  Pixix/App       launch, menus, settings, diagnostics
  Pixix/Viewer    window, canvas, gestures, folder browsing, image loading
  Pixix/Export    export dialog, saving
  Pixix/Editor    editor controller, tools, inspector, dialogs
  Pixix/Capture   screenshots and the color picker: shortcuts, menu bar icon, screen grabbing, the overlays
  Pixix/Player    the player windows, their controls and playlist, the connection to the player process
Tests/
  PixixCodecTests/
  PixixEngineTests/
  PixixMediaTests/
Resources/        Info.plist, the player process's Info.plist, icon
Scripts/          build-app.sh, build-media.sh, run.sh, make-icon.swift
```

`PixixCodec`, `PixixEngine` and `PixixMedia` do not import AppKit windows and are tested without launching the app.

## 6. Viewer

**Window.** Dark background, image centered. Each picture opened from Finder gets a window of its own, a step down and to the right of the last one; opening what is already on screen brings that window forward, and a setting makes pictures share one window instead. `⌥⌘N` opens another window on the same picture. Arrows overlaid on the left and right appear when the mouse moves. Top bar: Edit, Rotate, Delete, Info, Export, Share. Bottom: zoom out, zoom in, Fit, 1:1.

**File list.** Every supported image in the folder of the opened file, sorted by name the way Finder does (`localizedStandardCompare`); sorting by date is a setting. If several files are opened from Finder at once, only those are browsed. Opening or dropping a folder browses the pictures in it. The folder is watched, so added and removed files are picked up.

**Navigation.**

| Action | How |
|---|---|
| Next and previous | `←` `→`, on-screen arrows, two-finger horizontal swipe, mouse side buttons, mouse wheel off the picture, sideways wheel |
| First and last | `Home`, `End` |
| Zoom | Pinch, `⌘+`, `⌘−`, mouse wheel over the picture |
| Fit and 100% | Double click or double tap, `⌘0`, `⌘1` |
| Pan a zoomed image | Drag, two fingers; in the editor the mouse wheel, `Space` and the middle button |
| Full screen | `F`, `⌃⌘F` |

The swipe versus pan conflict is resolved like this: while the whole image fits in the window, a horizontal swipe browses. When it is zoomed in, two fingers pan it, and browsing fires only on a new gesture that starts at the edge. An ordinary mouse wheel is told apart from a trackpad by `hasPreciseScrollingDeltas`: the trackpad pans and browses, and the wheel zooms while the pointer is over the picture and browses everywhere else — over the background, the arrows and the thumbnail strip. A sideways wheel always browses. The editor does not browse, and there the wheel scrolls, as in Paint.NET and every other editor; `⌘` or `⌥` makes it zoom, and a picture that fits whole along an axis does not drift along it. While the wheel keeps turning in one spot it keeps doing what it started with, because zooming out and turning the page both change what is under the pointer.

One notch of the wheel is one fixed step, whatever the speed of the wheel: the levels are evenly spaced inside each doubling (50, 60 … 100, 120 … 200), and the fitted size is a stop on the way through. The first side button of a mouse goes to the next image and the second to the previous one, anywhere in the window.

**Browsing speed.** Decoding happens off the main thread and is cancelled when flipping quickly. Neighbors within ±2 files are preloaded. The cache (`ImageLoader`) is there to make flipping back and forth instant, not to remember a folder: it holds at most 24 pictures and a sixteenth of the memory, up to 1 GB, counting each picture twice because Core Animation may keep a copy of what it has shown. A picture that would take more than half of that is not kept; the window holds the picture it shows, and the editor and saving take it from there. When a window closes, what only it wanted is dropped, so with the menu bar icon the process does not sit on decoded pictures for days; when macOS runs short of memory, everything is.

**Decoding without second copies.** A full-size picture comes straight from ImageIO, which Core Animation shows without copying it; the thumbnail call is only used for previews. A picture with an EXIF rotation is turned by vImage into an IOSurface that the canvas shows directly. The thumbnail call with its own rotation drew the decoded file into a second bitmap and Core Graphics kept the first in its cache, and Core Animation copied every picture it had not got from ImageIO, on the main thread (120–240 ms for a 30 MP photo) and into memory that `malloc` kept after the copy was gone.

**Animation.** GIF, APNG, animated WebP, HEIC and AVIF play with their native delays. `Space` pauses, `,` and `.` step frame by frame. Frames are decoded ahead in a ring buffer rather than all at once, so a long GIF does not eat memory.

**File actions.** Rotation without re-encoding where the format allows it (the orientation tag is changed); where it does not, the file is encoded again, so the bytes it had are kept for undo and written back exactly. Delete to Trash with `⌘⌫` and `Delete`, rename with `F2`, duplicate, copy to a folder and move to a folder; all of them can be undone and redone, and the folder last used is offered again, which is what sorting a shoot needs. Copy image with `⌘C`. Info with `⌘I`: a histogram, dimensions, file size, format, date, camera, color profile, and the coordinates with a button that opens the place in Maps. Show in Finder, Set as Wallpaper, Print. A right click on the picture brings up the same commands.

**Live Text.** Text in a picture can be selected with the mouse and copied; links, addresses and QR codes in it work as they do in Preview. Recognition and the selection are the system's (VisionKit). It starts a moment after a picture has settled at full size, never before the first frame, and is cancelled when flipping on. Clicks that are not on text go to the picture as before. `⇧⌘T` turns it off.

**Default app.** `Info.plist` declares the image types. Installing with `build-app.sh --install` makes Pixix the default for every type it reads, through `NSWorkspace.setDefaultApplication`; Settings has the same as a button. The apps displaced are saved, and one command or button hands the types back. That direction is not silent: macOS asks for confirmation once per file type.

## 7. Export and conversion

One dialog, opened with `⌘⇧E`:

- **Format:** JPEG, PNG, WebP, HEIC, AVIF, TIFF, GIF, BMP.
- **Size:** pixels, percent, or presets by long edge (1280, 1920, 2560). An aspect lock; unlocked means stretching.
- **Quality:** a slider, plus a "no larger than N KB" mode where quality is found automatically.
- **Output file size** is shown live: encoding runs in the background on every settings change.
- **Other:** strip metadata and location, convert to sRGB, background color when saving a transparent image as JPEG.
- **Destination:** next to the original (a number is appended if the name is taken), or a chosen location.
- **Presets:** saved sets of settings. `⌘E` repeats the last export with no dialog — that is the "one click".

Animated files convert with frames preserved: GIF ↔ WebP ↔ APNG, with resizing applied to all frames.

**Video and sound** convert from the player that plays them, with the same `⇧⌘E`, there called Convert. The dialog asks only what matters for the format chosen:

- **Video:** MP4 with H.264 (plays everywhere) or HEVC (the Mac's own encoder, quickly, tagged hvc1), WebM with VP9, MOV with ProRes 422 for editing, GIF (one pass that finds the clip's own 256 colors). Quality in three steps rather than a CRF number, a smaller height, the sound's bitrate, or no sound.
- **Without encoding again:** the same streams in an MP4 or an MKV, in seconds and without loss. This is the cure for HEVC tagged `hev1`, which QuickTime, Safari and Photos refuse: the MP4 comes out tagged `hvc1`.
- **Sound only,** from a video or a song: MP3, AAC, Apple Lossless, FLAC, WAV, Opus, or the sound exactly as it is in the file, in the kind of file it belongs in. Tags go along.
- **A part:** a start and an end, typed or taken from where playback is.

The work is done by the `ffmpeg` command the app carries in `Contents/Helpers`, run as a process: it cannot take the app down, it is stopped by the Stop button and by quitting, and its progress comes from its `-progress` output, with the time left. It writes to a hidden file beside the result, renamed when it finishes without an error, so a stopped or failed conversion leaves nothing. The result goes next to the original (numbered if the name is taken) or where a save panel says; it can be shown in Finder or opened, a sound taken out of a video in the audio player. `ConversionSettings` in `PixixMedia` turns the choices into arguments and is tested without running anything.

Later: batch conversion of several selected files, of pictures and of videos alike.

## 8. Editor

One engine and two levels of interface. Under the hood the document is always layered; an ordinary photo is a document with one layer.

### 8.1. Quick edits

The Edit button turns the viewer window into the editor: a tool strip on the left, and on the right one panel with the tool's options, the layer's properties, adjustment sliders, layers and history.

- **Crop:** free frame, fixed ratios (original, 1:1, 4:3, 3:2, 16:9 and their portrait versions), custom ratio, straighten, flip, rotate by 90°. The frame can be dragged beyond the image, which extends the canvas. An edge snaps to the border of the picture only when it overshoots it by a few points, never from inside, so it can be set a pixel in from the border; a handle keeps its distance from the pointer instead of jumping to it. The arrow keys move the edge or corner dragged last by a pixel, ten with Shift, or the whole frame after it was moved. The frame is not part of the document, so it keeps a short history of its own: `⌘Z` takes back the last drag, run of arrow presses or Escape before it reaches the document's history. A frame the user set and did not apply is never dropped in silence: switching to another tool, rotating, flipping, resizing and saving apply it first (one step of history, so `⌘Z` brings the picture back), and Done, closing the window and quitting ask, with Crop and Save among the answers. Inside the frame the cursor is four arrows, not the open hand, which belongs to Space and means moving the picture.
- **Resize:** proportional or stretched.
- **Adjust:** brightness, exposure, contrast, highlights, shadows, saturation, vibrance, temperature, tint, sharpness, vignette.
- **Filters:** presets of the same parameters.
- **Markup:** arrow, line, rectangle, ellipse, text, speech bubble, numbered badge, pen, highlighter, blur region, pixelate region, spotlight. Text and shapes can cast a shadow. Each click of the badge tool adds the next number. A speech bubble is text with a filled box and a tail whose tip has a handle of its own. A spotlight leaves its area alone and darkens the rest; several spotlights are applied together, so one does not darken another.
- **Typing on the canvas.** Text is typed where it stands. Each word, or each burst after a pause, is a step of undo. A text or speech bubble added by a click and left without typing goes away again, history step and all. The letters are drawn by the document as always; the keyboard goes to a text view nobody sees, which brings input methods, word movement and the clipboard, and its text and selection are mirrored onto the layer, where the caret and the selection are drawn from the same Core Text layout that draws the letters.

### 8.2. Document model

- **Canvas:** size, the color space of the opened picture, 8 bits per channel, at most 16384 px per side.
- **Layers:**
  - raster — premultiplied BGRA pixels in one IOSurface per layer, shared by Core Graphics (painting on the CPU) and Core Image (compositing on the GPU);
  - object — text, shape, arrow; stays editable until explicitly rasterized;
  - effect region — blurs or pixelates everything beneath it, or as a spotlight darkens everything around it; also stays an object and can be moved.
- **Every layer has:** an affine transform into document space, opacity, blend mode, visibility, lock, adjustment sliders and a filter preset. Because placement is a transform, crop, resize, rotate, flip and canvas size only rewrite transforms and never resample pixels. A layer is baked to canvas-sized pixels the first time it is painted on.
- **Selection:** a mask. Rectangle, ellipse, lasso, magic wand; add, subtract, intersect; feather. Tools and effects act within the selection. Select Subject fills the mask with what the picture is of, found by the system (Vision); Remove Background keeps only that part of a layer.
- **History:** a list of operations with a panel, as in Paint.NET. The document state is a value whose copies share pixel storage, so most operations are recorded as a pair of states. Brush strokes and fills, which change pixels in place, store the changed rectangle before and after, compressed. Consecutive changes from one slider or handle drag merge into one step. The list is capped at 300 steps and 3 GB; the oldest steps are dropped.

This is a deliberate improvement over Paint.NET, where text and shapes turn into pixels as soon as they are committed.

### 8.3. Rendering

Layers are assembled into a Core Image chain and rendered into a document-sized IOSurface, which Core Animation scales and pans. Two surfaces alternate, because Core Animation only notices new contents. A brush stroke re-renders only the rectangle it touched. Above 400% zoom, pixels are drawn unsmoothed. The selection outline is computed on the GPU at screen resolution from the mask itself, so it works for any selection shape. Flood fill and the magic wand run on the CPU as a scanline fill; no custom Metal shaders turned out to be needed.

### 8.4. Paint.NET parity

**First tier — the editor is not useful without these:**
- layers: add, delete, duplicate, merge down, flatten, reorder by buttons or by dragging, rename, opacity, blend modes, properties; the list shows a small picture of every raster layer;
- move and transform with a frame and handles;
- selection: rectangle, ellipse, lasso, magic wand; crop to selection;
- canvas size with anchor, image size, rotate, flip;
- brush, pencil, eraser, fill, gradient, color picker;
- text, shapes, lines, arrows;
- clipboard: paste as new layer, paste as new image, copy merged;
- dragging an image into the window creates a new layer;
- history panel.

**Second tier:**
- clone stamp, recolor;
- adjustments: curves, levels, hue and saturation, invert, black and white, sepia, posterize, auto levels;
- effects: blurs (Gaussian, motion, radial, zoom), sharpen, add noise and reduce noise, glow, vignette, red eye, distortions, emboss, edge detect, oil painting, pencil sketch;
- rulers, grid, units.

**Not planned:** plugins, the `.pdn` format, tablet pressure.

### 8.5. Saving

| Command | Shortcut | Behavior |
|---|---|---|
| Save | `⌘S` | Overwrites the original file in its own format, no dialog |
| Save As… | `⌘⇧S` | Saves a copy under a new name, location or format; the original is untouched |
| Save as Pixix Project… | `⌥⌘⇧S` | Saves a `.pixix` project with the layers intact |
| Export… | `⌘⇧E` | The conversion dialog from section 7 |

Save As and Export open the same dialog. Save As starts from the original format and size; Export starts from the last used settings.

Details of Save:

- The write is atomic: a temporary file next to the original, then a replace. A failed save never leaves a half-written original.
- The first Save of an editing session moves the file as it was to the Trash, where Put Back restores it; later Saves of the same session replace the session's own work and keep nothing. A setting turns this off. On a volume without a Trash the file is simply replaced.
- A document with layers or objects is flattened into the file. The session keeps its layers and history, so editing continues; once the window closes, only the flattened image remains. To keep layers, use Save as Pixix Project.
- Lossy formats are re-encoded at high quality. Metadata and the color profile are preserved.
- If the original is in a format that cannot be written (JPEG XL, RAW, PSD) or is an animation, Save opens Save As instead.
- After Save As from the editor, the session continues on the new file, as in any document app — when that file holds the document at its own size. A copy made smaller is an export: the full-size edit stays unsaved and the next Save still goes to the original.
- A save notes the state of the history when it takes the picture, not when the write lands, so a change made while a slow format is encoding stays unsaved.
- Leaving the editor, closing the window or quitting with unsaved changes asks first. Quitting asks window by window and closes nothing until every answer is in; Cancel on any of them leaves everything open.
- A picture that was never a file (pasted, a screenshot) has no original to save next to: the dialog's only way forward is choosing a place. Cancelling that panel goes back to the dialog with its settings.
- A window cannot trash, rename, move or turn a file that another window has open in the editor.
- For a `.pixix` project, Save writes the project.

**The `.pixix` project:** a package directory with `manifest.json`, one PNG per raster layer and a flattened preview. It needs no third-party library.

### 8.6. The meme scenario

1. Open the template.
2. Drag your photo into the window or paste with `⌘V` — a new layer with a frame appears.
3. Pull the canvas downward with the crop tool.
4. Drag the photo below the template and fit it by the handles.
5. `⌘⇧S` — save as a new JPEG.

The scenario must work without the layers panel and without reading any help. This is the completion criterion for phase 4.

Steps 2–4 also exist as one command: Layer › Add Image Below (`⌥⌘B`) extends the canvas and puts the chosen picture there, scaled to the width of the canvas. Add Image to the Right does the same sideways.

### 8.7. Screenshots

An option in Settings, off by default. The reference is Sleekshot.

**Staying alive.** A global shortcut needs a running process, which is at odds with "closing the last window quits". The choice is the user's: with the option on, `CaptureAgent` claims the shortcut (Carbon `RegisterEventHotKey`: no permission, no event tap, any input language), puts an icon in the menu bar, and switches the app to `.accessory` when its last window closes and back to `.regular` when one opens. Start at login is `SMAppService.mainApp`; a login launch opens no window. One process, so one Screen Recording permission.

**Not quit by others.** Utilities that give the Mac the habit of Windows watch every app's windows and send it Quit when the last one closes; DockDoor does, with its "quit app on window close" option, a second and a half after the window is gone, and has no list of exceptions. Without the menu bar icon that is harmless: Pixix has quit by then. With it, the request undoes what the user asked for, and it comes after any window, a viewer or Settings alike. So `applicationShouldTerminate` looks at who sent the Quit event (`keySenderPIDAttr`), and `CaptureAgent.declinesQuit` turns it down when the sender is another app that is not Apple's and one of Pixix's windows closed within the last six seconds. Everything else quits as ever: the app's own menu and shortcut, the Dock, logout, a script, and any app at another moment. Rejected: naming DockDoor in the code, which would miss the next such utility; and refusing every Quit from outside, which would break the ones the user means.

**Freezing the screen.** The shortcut takes a picture of every display (`SCScreenshotManager`, at full resolution, without the pointer) and puts a borderless panel over each, showing that picture. The selection is cut from the frozen picture, so menus and hover states survive, and pixelate and blur have pixels to work on. Rejected: a transparent overlay with the capture at the end — markup would have nothing under it to blur, and the overlay would have to be kept out of its own picture.

**The small editor is the editor.** The frozen display becomes a `Document` with a locked background layer, shown by the same `CanvasView` at one image pixel per screen pixel, with an `EditorController` on it. The overlay is its `EditorHost`, as the viewer window is in the full editor. So arrow, line, pen, highlighter, rectangle, ellipse, pixelate, blur, text and badges are the tools of section 8.1, and undo is the document's history. The selection is not part of the document, so its changes are kept beside the history, each tagged with the length of the history at the time, and `⌘Z` takes back whichever came last: a frame or a piece of markup. `Esc` with markup on the screen asks for a second press (an open popup closes first), since one press meant for the end of typing must not throw the work away. The overlay adds the selection frame, the routing of the mouse (corners and edges of the frame resize it; inside, the tool draws; the pointer tool on bare screen moves the frame) and three panels: the size label with its menu of proportions and sizes, the tools beside the selection, the actions under it. The panels move to the other side or inside the selection when the screen edge is in the way.

**Results.** Copy puts the selection on the clipboard at its on-screen size. Save writes PNG or JPEG into a folder without asking, tagged with the display's resolution; Save As asks. Copy Text runs the selection through VisionKit. Open in the Editor crops the document to the selection and hands it, object layers and all, to an editor window: the markup stays editable.

**Hints.** Tooltips of the system open under a window of the overlay's level, so the panels say what a button does themselves, beside the button, and watch the pointer with tracking areas that work whether or not the app is the active one.

**Memory** (measured 2026-10-08 with `--memory`, on a 3024 × 1964 display). Waiting in the menu bar: about 10 MB freshly started, about 85 MB after a few screenshots, none of it pictures. A capture with markup costs about 250 MB while the overlay is up and gives it back when dismissed, except some 40 MB of caches; eight captures in a row settle at the same figure, so nothing leaks. For comparison, the viewer holds about 260 MB on a 16 MP picture and the editor about 460 MB on opening one. Browsing (measured 2026-11-14, `viewer-closed` on sixteen 30 MP photos): one window with one picture about 190 MB; a second window after twelve more pictures about 550–650 MB; that window closed, about 300–400 MB, the most of it the first window's picture. Before the cache was bounded and the decoding changed, the same run held 5.6 GB, and a process left in the menu bar for two days had grown to 3 GB.

**Selection arithmetic** — a frame pulled by corners and edges, held to proportions, kept on the screen — is `FrameGeometry` in the engine, shared with the crop tool and covered by tests.

**Recording the screen.** The overlay's selection doubles as the frame of a recording. The record button turns the row of actions into a choice of sound — the Mac's, the microphone, both, neither — remembered for the next time, because what is wanted changes from one recording to the next and Settings is too far away for that. Record closes the overlay and `ScreenRecorder` records that rectangle of the live display with ScreenCaptureKit; the frames (already in the encoder's 4:2:0 format), the Mac's sound and the microphone go to `RecordingWriter`, which encodes them with AVAssetWriter in hardware. `SCRecordingOutput`, which writes the file by itself, was the first version, but it puts all sound in one track. With both sounds the file has three: first the two mixed by `AudioMixer`, then each on its own, the three in one group of alternatives with the mix as the default, so a player plays the mix and only the mix, and an editor can take the voice apart. The two sources come from different clocks at their own rates; the mixer turns both into 48 kHz floats and lays each part at the sample its time stamp names, following on from the previous part when the stamps wobble by less than 50 ms. With one sound there is one track and no mix. The pointer and clicks (an option) go in too. Pixix's own windows are not left out, since a player or the editor may be what is being shown; what is left out are a red frame just outside the recorded part and a panel beside it with the time and a Stop button, which say that a recording is under way and what it covers. The menu bar icon is a red Stop button with no menu meanwhile, and the screenshot shortcut stops it as well; quitting stops it first and then quits, so the file is whole. The result goes into the screenshots folder and opens in the video player, from which Convert trims it or makes a GIF of it. Markup belongs to the frozen picture and cannot be drawn on a live recording, so a selection with markup says so instead of recording. The recording needs the same Screen Recording permission as screenshots; the microphone asks for its own. A scripted run never records: a stand-in feeds the frozen picture and two made-up tones, one at another sample rate, through the same writer and mixer, so everything but the capture itself is checked and the screen is not seen. Considered and left out for now: a whole window followed as it moves, a countdown, pausing, and the system's own picker (`SCContentSharingPicker`), whose interface is not ours.

### 8.8. Color picker

An option in Settings, off by default and switched on separately from screenshots, with a global shortcut of its own (`⇧⌘1` until another is recorded).

**The same machinery.** `CaptureAgent` runs while either option is on: one process, one menu bar icon, one Screen Recording permission, a hot key for each. Every hot key of an app is offered to every Carbon handler, so `GlobalHotKey` carries an id and passes on a press that is not its own. One press cannot start two things: if both shortcuts are the same, the screenshot keeps it and Settings says so. A press made while a menu of Pixix is open would wait in the event queue until the menu closed, because the menu's loop reads only the events it wants; while any menu is open a timer takes such presses out of the queue (`HotKeysDuringMenus`), so the screen is taken with the menu on it, as macOS does, and the menu closes before the overlay comes.

**Freezing the screen,** as a screenshot does, and for the same reasons: hover states and open menus stay as they were, and the magnifier has pixels to read without capturing the screen over and over. `PickerSession` puts a borderless panel over every display with the picture of it, and copies the pixels once into a `PixelBuffer`, so reading one and enlarging a few is a matter of indexing memory.

**The magnifier** sits beside the pointer, below and to the right, and moves to the other side at the edge of the screen. It shows 25 × 25 pixels at 8 points each, with a grid, the middle pixel framed, a band of its color, and a line per notation. The arrow keys move by one pixel (ten with `⇧`) and take the pointer along, because a hand on a mouse cannot. The system's own `NSColorSampler` was rejected: it shows no values and cannot be given any.

**Values are sRGB.** The picture is in the display's color space; a pixel is converted to sRGB before it is written down, so a page that says `#FF0000` reads as `#FF0000` on a wide-gamut display too. The notations are `ColorNotation` in the engine: HEX, RGB, RGB as fractions of one (what Swift, Core Graphics and shaders take), HSL, HSB and OKLCH (what newer style sheets write; Björn Ottosson's OKLab, checked against the published values of the primaries). All are counted from the same three bytes, so that they name one color. Settings chooses which are shown — HEX, RGB and HSL to begin with, at least one always — and can leave the `#` out of HEX. Considered and left out: Display P3, the one notation that would say more than sRGB does on a wide-gamut display, for later; CMYK, which without the profile of a particular press gives numbers that match nobody's; HWB, Lab, XYZ.

**A click** does one of two things, chosen in Settings, and `⌥` does the other: copies the color in one notation, announced by the same pill at the bottom of the screen a screenshot uses; or opens a small floating panel with every notation and a button to copy each. The panel is non-activating and cannot become main, so it takes neither the keyboard from the app in front nor a place in the Dock.

**Settings** grew past the height of a laptop screen with this, and is now three pages — General, Screenshots, Color Picker — the last two each ending with what they share: start at login, and the permission.

### 8.9. Video player

**Three players, not one.** Pictures, videos and music are three kinds of thing with three interfaces: the picture viewer shows only pictures (and animations), the video player only videos, the audio player only music. `MediaKind` sorts a file by its extension. Opening a mix opens each part in its own window, a playlist takes only files of its own kind, and Next in the video player never lands on a song or a photo. Most players treat all three as one, and a playlist that interleaves an album with home videos is the result.

**Any format.** AVFoundation plays MP4 and MOV, and HEVC only with the `hvc1` tag, not the `hev1` many encoders write; it does not play MKV, WebM or AVI. The player is built on libmpv over FFmpeg instead, as IINA and most players on the Mac are. mpv brings decoding with VideoToolbox, subtitles through libass, frame-exact seeking and a render API that draws into a surface of ours, so the interface stays our own. IINA itself was considered and left: it is a whole app with its own interface, and what it adds over libmpv is that interface.

**Building it.** `Scripts/build-media.sh` builds FFmpeg 9.1 (with the `ffmpeg` command, which converts), libmpv 0.42 and libplacebo, with dav1d, x264, libvpx, Opus, LAME, libass, FreeType, FriBidi and HarfBuzz linked into them statically, from pinned archives with checked hashes, with only the Command Line Tools: meson and ninja go into a Python virtual environment in the cache, pkgconf is built first. The result is eight dynamic libraries and `ffmpeg`, which `build-app.sh` copies into `Contents/Frameworks` and `Contents/Helpers` with their licenses. mpv's Cocoa output needs its Swift part, which needs Xcode, so it is switched off; mpv is built with plain OpenGL and the script patches its build file so that VideoToolbox frames still reach OpenGL without a copy. The app grows from about 7 MB to 40.

**A process of its own.** The player runs in `PixixPlayer.xpc`, an XPC service inside the app, which loads libmpv with `dlopen`. A file that crashes a decoder takes down that process and nothing else: the editor with unsaved work and the picture windows go on, and the player window says it is starting the player again. launchd holds back a service that crashed within about ten seconds of starting, so the restart can take that long. One process serves every player window.

**Frames.** The service draws each frame with mpv's OpenGL renderer into one of three IOSurfaces, waits for the GPU and sends the surface's id over the connection. The app hands the surface to a layer's `contents` on the connection's queue, so the main thread is not in the path of a frame. Resizing the window makes new surfaces at the new pixel size, debounced while the window is being dragged. The surfaces are marked sRGB; colors pass through unchanged, as in the picture viewer. Properties — position, duration, tracks, tags — come as JSON events, the position at most ten times a second.

**Priority.** An XPC service runs at the priority of the app only while it holds a message from it. Between messages macOS treats it as background work: its threads drop to the lowest priority and its timers fire up to a tenth of a second late. mpv plays on its own, between messages, and its clock lives in timed waits; it woke late for frame after frame, found them overdue and dropped them, and 60-frame video reached the window at 15 to 30 frames a second in uneven bursts. Two things fix it. While something plays, the app sends `hold`, which the service leaves unanswered until the player pauses or closes, so the boost stays. And mpv is created on a user-interactive thread, which every thread it starts inherits, and whose timers macOS keeps on time whatever the process. The `video-smooth` scenario counts the frames that reach the window.

**Tracks and languages.** The subtitles button names the sound and the subtitles that are on, by the track's own name (MP4 files of some tools keep it in a `name` tag, which mpv passes on only among the stream's tags) or its language, and a note names the track each time it changes. Settings › General › Playback gives the languages a video starts with; they reach mpv as `alang`, `slang`, `sid=no` and `subs-with-matching-audio` with each `loadfile` (`TrackLanguages`), so a change holds from the next file and nothing has to restart. Subtitles in the chosen language are skipped when the sound is in it unless asked for: a dubbed film plays clean, a foreign one with subtitles.

**Arrows and subtitles.** `←` and `→` move by a share of the length (1% by default) or by seconds, as Settings › General › Playback says (`SeekStep`), the same whether the video plays or is paused; `⌥←` and `⌥→` step a frame, as `,` and `.` do, and a step made while playing stops on that frame. An earlier version stepped a frame with the plain arrows while paused, and the same key doing two things by the state of playback was found awkward in use. While the controls are up, the subtitles are lifted above them with mpv's `sub-pos`, in percent of the picture's height, and go back down with them.

**Dialogue Boost.** For films mixed with quiet speech and loud effects, watched at night with the volume low. It is a chain of FFmpeg filters in mpv's `af` list (`DialogueBoost` in `PixixMedia`): any layout is mixed down to stereo with the center channel, where a 5.1 or 7.1 mix keeps its voices, at full level and the surrounds at half; `stereotools` raises the middle of the stereo picture over its sides and an `equalizer` adds a little presence around 3 kHz (the Voice slider); `acompressor` with make-up gain lowers the loud parts and lifts the rest (Even Out Loudness); `alimiter` keeps the peaks under −1 dB; and `aresample` lays the two channels back into the layout the sound came in. On a test film of quiet speech in the center and loud noise around it, effects that stood 19 dB over the voice stand 3 dB over it at the middle setting, and are not louder than before. The state belongs to the window and is not saved: it stays from file to file and a new window starts without it. A machine-learned separation of voice from the rest, as some televisions do, would need a library of its own and was left out.

Everything changes while the sound plays. The sliders' values are runtime options of their filters and go to mpv with `af-command`, which changes the running graph without rebuilding it. mpv builds a lavfi graph again from its string after every seek and with the next file, so once the sliders have rested for a second (or at once, before a seek or a load) the string is set again with the new values; that rebuild, and turning the boost on or off, keep the audio output open only because the chain ends in as many channels as it began with. With a channel count of its own the chain made mpv close and reopen the output at each switch (`keep_weak_gapless_format`), a gap in the sound. A file of another layout gets the chain again for its own.

**Picture in Picture.** The player window itself becomes a small one: it floats (`.floating` level, on every space and over full-screen apps), loses its title-bar buttons, the title and the playlist, and its controls shrink to the seek bar, play and pause and a button back. Its frame is saved under its own key, and the window's own frame autosave is switched off meanwhile so that the small frame never replaces the big one. Everything else stays as it is: the same frames, keys, menus and subtitles. The system's `AVPictureInPictureController` was tried first and dropped: with a sample-buffer source it showed our layer unscaled, a corner of the picture, and it has no call for a position, so its bar could not be dragged; only an `AVPlayer` source has those, and mpv's frames do not come from one. The private PiP framework that some players use is not touched.

**Playing a folder, as Media Player Classic does.** Opening a file plays only that file. Next and Previous step through the other videos in its folder, in the order the picture viewer uses. The playlist is separate and empty until something is put in it; while it has files they play one after another and Next and Previous move within it. It repeats all, repeats one, or shuffles (each round in a new order, not starting with the file that ended the last one). `PlayQueue` in `PixixMedia` holds all of this and is tested on its own.

**The window** is sized to the video, at most 85% of the screen, black, with the title bar over the picture. The name there is white with a thin dark outline and a soft shadow, to read over a bright scene. The controls float over the bottom and go away after two and a half seconds of playing with the pointer still. A click pauses; a double click is full screen, so the single click waits out the double-click interval. A click on an empty place of the controls or the playlist does nothing: it is a button missed, not a click on the video. A click on the seek bar is one seek, at once, and a drag goes by keyframes and ends where it is let go; on a file where a point of the bar is a second or more, that seek too lands on a keyframe, because an exact one decodes from the keyframe before it and can hold the picture still for a second, and a keyframe is at most a few points away there. The mouse wheel is the volume and a sideways trackpad swipe seeks. Keys are read by key code in the window, not as menu shortcuts, so they work with any keyboard layout and do not swallow typing. Volume, repeat and shuffle are remembered.

### 8.10. Audio player

**A window for music, not a video window without a picture.** It is small: the cover on the left, the title, artist, album and year from the tags beside it, the format (codec, sample rate, channels) under them, then the seek bar, the buttons and the volume. The playlist unfolds under the controls and folds the window back up when hidden. Without a title tag the file name stands in, without its extension.

**The cover** is what mpv shows for an audio file: the picture embedded in it or, failing that, a `cover.jpg`, `folder.jpg` and the like beside it, as a one-frame video. It reaches the window through the same IOSurfaces as a film. mpv is given a surface of the picture's proportions, large enough to cover the square, and the layer crops it.

**Now Playing and the media keys.** The player that last started playing takes Control Center's Now Playing and the remote commands — play, pause, next, previous, a position — from `MPRemoteCommandCenter`, with the title, artist, album, cover and time; it gives them up when its window closes. The time is sent again only after a seek, since macOS moves it along by itself. Linking MediaPlayer made no difference to the cold start of the picture viewer (twelve interleaved launches of each build). The video player takes part as well, without a cover.

**One player per kind, the same rules.** The keys, Next and Previous through the folder, the playlist with repeat and shuffle, the separate process and starting again after a crash are the video player's, shared in `PlayerWindowController`, `PlayerModel` and `PlayQueue`. A song never goes into a video playlist, nor a video into a song's.

## 9. Phases

Every phase ends with an app that can be used.

| Phase | Contents | Done when | Status |
|---|---|---|---|
| 0. Skeleton | Package, build and signing script, icon, git, opening a file from Finder | A double click opens an image; closing the window removes the Dock icon; cold start is measured | Done |
| 1. Viewer | Zoom, pan, browsing by every method, preloading, animation, rotate, delete, info, full screen, default app | Pixix replaces Preview in daily use | Done |
| 2. Export | Dialog, all formats, size, quality, size estimate, presets, libwebp, animation conversion | A large PNG becomes a small JPEG in two actions | Done |
| 3. Quick edits | Engine foundation: document, rendering, history. Crop, ratios, resize and stretch, sliders, filters, Save and Save As | Crop, adjust and save without leaving the viewer window | Done |
| 4. Markup and layers | Object layers, blur and pixelate regions, image layers, transform frame, canvas extension, layers panel, `.pixix` format | The meme scenario works with no hints | Done |
| 5. Raster editor | Selections, brushes, fill, gradient, clone stamp, blend modes, history panel, adjustment and effect menus | The first tier of 8.4 is covered, then the second | Done, except the items in section 12 |
| 6. Polish | Settings, thumbnail strip, slideshow, batch conversion, printing, `.pixix` previews in Finder, images above 100 MP | — | Settings, thumbnail strip, slideshow and printing done; the rest is not |
| 7. Screenshots | Global shortcut, menu bar icon, frozen-screen overlay, selection with size and proportions, markup in place, copy, save, text recognition, hand-off to the editor | A part of the screen is on the clipboard, marked up, without a window opening | Done. Checked by scripted scenarios on a picture standing in for the screen, and used by the author on a real one; section 12 lists what nobody has tried |
| 8. Color picker | A second global shortcut, frozen-screen overlay with a magnifier, values in six notations, copy on click or a window with the values, the choice of notations | A color from anywhere on the screen is on the clipboard in two actions | Done. Checked by scripted scenarios on a picture standing in for the screen; not yet tried on a real one |
| 9. Video player | Media libraries built from source, the player process, the window and its controls, folder browsing and the playlist, tracks and subtitles, saving a frame, recovery from a crash | MKV, WebM, AVI and HEVC with either tag play from a double click in Finder | Done. Checked by scripted scenarios with sound off; watching with sound and the feel of the controls are for a person to try |
| 10. Audio player | The window with cover and tags, the playlist under it, Now Playing and the media keys, file types and the default app | A folder of FLAC plays from a double click, with the cover, and the keyboard's play key pauses it | Done. Checked by scripted scenarios with sound off; Now Playing and the media keys are off in such runs and are for a person to try |
| 11. Screen recording | Record from the screenshot overlay's selection, the sound chosen there each time, a frame and a Stop button beside the recorded part, the sources in tracks of their own with their mix first, the result in the video player | A part of the screen is an MP4 in the screenshots folder in three clicks | Built. Checked by a scripted scenario with a stand-in recorder and made-up sound |

"Done" means built and checked by the unit tests and by scripted screenshots of the running app (see AGENTS.md). In 0.2.0 the viewer gained several windows, folders, file operations, a context menu, Live Text and the histogram, and the editor gained typing on the canvas, speech bubbles, badges, spotlights, shadows, Select Subject, Add Image Below and a straightened crop frame that shrinks to fit: a tilted frame is made smaller about its center until no corner is empty, unless it was pulled past the picture on purpose. Gesture feel — swipe thresholds, pinch, the hand on a real trackpad — has not been tried by a person yet.

Phases 0–2 remove the main pain. Phases 3–4 solve the meme task. Phase 5 is the largest and can be stretched out.

## 10. Risks

- **Gestures.** Separating the browsing swipe from the two-finger pan will take threshold tuning on a real trackpad.
- **Very large images.** The viewer shows anything macOS can decode. The editor refuses pictures above 16384 px on a side, and every raster layer costs width × height × 4 bytes, so a 100 MP document with several layers is heavy. Tiled storage would lift both limits.
- **Editing animation.** Frame-by-frame drawing on an animation is not planned: only resizing and conversion of all frames. Entering the editor takes the frame being shown, and Save then becomes Save As so the animation is not overwritten by a still.
- **Overwriting on Save.** `⌘S` replaces the original with no confirmation, and for JPEG that means a lossy re-encode. Mitigations are the atomic write, undo within the session, and the original left in the Trash by the first Save.
- **File order.** The sort order of a specific Finder window cannot be read without a separate permission to control Finder. We sort by name; Settings offers date and size.
- **Folder access.** On first access to Downloads, Documents, Desktop and cloud folders, macOS asks for permission — once per folder.
- **Screen Recording permission.** Screenshots need it, and macOS ties it to the code signature. A build signed with a stable certificate keeps it; the ad hoc signed releases may be asked again after each update. macOS has also been known to ask periodically whether an app may go on seeing the screen.
- **The media libraries** are built from source and grow with every FFmpeg and mpv release; a new version of either can break the build script, which pins both. The first build takes about a quarter of an hour, on GitHub too, where it is cached.
- **No Xcode** means no Instruments and no graphical debugger. Launch timing is measured with the `--timing` switch and `PIXIX_TRACE`, the interface is checked with scripted screenshots, debugging goes through `lldb` in the terminal.

## 11. Decisions

1. Bundle identifier: `me.fedorananin.pixix`.
2. An ordinary mouse wheel zooms over the picture and browses everywhere else.
3. `⌘S` overwrites the original; `⌘⇧S` saves a copy.
4. The interface is English only. `README` and `AGENTS.md` are English only.
5. The project and its git repository stay in OneDrive. Build caches, intermediates and the built app live under `~/Library/Caches/Pixix`.
6. The source is public under the GNU GPL, version 3 (until 0.5.0 it was the MIT License). The players are built on mpv and FFmpeg configured with GPL parts, and the author chose to follow them rather than build a GPL-free FFmpeg. Releases are built by GitHub Actions, signed ad hoc and not notarized; users clear the quarantine flag with one command.

## 12. Not done

- **Converting several files at once,** and converting a file that is not playing, from Finder.
- **The players in daily use:** watching and listening with sound, Now Playing and the media keys, picture-in-picture, HDR output (frames are 8-bit sRGB), resuming where a file was left, cue sheets.

- **Trying the rest of screenshots on a real screen.** The scripted scenarios run the overlay on a picture from a file, and the author has taken screenshots with the shortcut on a single display. Not tried by anyone: the overlay over full-screen apps and on a second display, typing through an input method, the menu bar coming back when a window opens from the menu bar state, and the launch at login.
- **Trying the color picker on a real screen.** The scripted scenarios move the magnifier over a picture from a file and check the values, including on a Display P3 picture. Not tried by anyone: the pointer's shape over the overlay, the arrow keys taking the pointer along, a second display, and the floating window over a full-screen app.
- **Display P3 values** in the color picker. The pixel is held to sRGB before it is written down, so a color outside it reads as the nearest one inside.
- **A history of picked colors,** and picking several in a row without pressing the shortcut again.
- **Decorative arrow styles** for screenshots. The reference has seven (a pointing hand, a brushed arrow, an outlined one); Pixix has one. They need drawing code in `ObjectRenderer` and an optional style field in `ShapeContent`.
- **A link to share a screenshot, scrolling capture, pinning a screenshot to the screen.** The first is what the reference has beyond this; a link would need a server.
- **Recording the real screen** has been built against ScreenCaptureKit and checked only through the stand-in: the scripted runs may not record the screen. A first real recording, with sound and the microphone, is for the author to try; so are a window followed as it moves, a countdown and pausing.

- **Batch conversion** of several selected files.
- **Finder previews for `.pixix`** projects. They need a Quick Look extension, which is an app extension target and awkward to build without Xcode. The project folder contains `preview.png`.
- **Tiled layer storage**, and with it images above 16384 px per side in the editor.
- **Recolor tool, red-eye removal, rulers, grid and units** from the second tier of 8.4.
- **A curves editor with a draggable curve.** Curves is five sliders.
- **Moving a selection outline** without its pixels, and transforming a selection.
- **Keeping the zoom while browsing**, to compare two shots at the same spot, and **HDR display** of pictures with a gain map. Both were considered and put off.
- **Trying by hand** what the scripted screenshots cannot reach: reordering layers by dragging, typing through an input method, selecting Live Text with the mouse.
- **Painting with pressure**, the `.pdn` format and plugins, as planned from the start.
- **The "stay warm" mode** from section 4. The measured cold start made it unnecessary so far.

