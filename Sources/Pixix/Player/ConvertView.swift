import AppKit
import PixixMedia
import SwiftUI

/// The Convert dialog of a player: what the file becomes, then the progress of making it, then the result.
@MainActor @Observable
final class ConvertModel {
    enum Stage: Equatable {
        case settings
        case running
        case finished(URL)
        case failed(String)
    }

    let kind: MediaKind
    let source: URL
    let sourceDuration: Double
    let sourceHeight: Int?
    let videoCodec: String?
    let audioCodec: String?
    let hasVideo: Bool
    let hasAudio: Bool
    /// Where playback is, for the buttons that set the start and the end there.
    let position: Double

    var settings: ConversionSettings {
        didSet { if settings.format != oldValue.format { clampFormat() } }
    }
    var startText = ""
    var endText = ""
    var stage: Stage = .settings
    private(set) var written = 0.0
    private(set) var startedAt = Date()
    @ObservationIgnored private var job: ConversionJob?

    init(kind: MediaKind, source: URL, session: PlayerSession, initial: ConversionSettings?) {
        self.kind = kind
        self.source = source
        sourceDuration = session.duration
        sourceHeight = session.videoSize.map { Int($0.height) }
        videoCodec = session.tracks.first { $0.kind == .video && !$0.isAlbumArt }?.codec
        audioCodec = session.audioCodec
        hasVideo = kind == .video && session.tracks.contains { $0.kind == .video && !$0.isAlbumArt }
        hasAudio = session.tracks.contains { $0.kind == .audio } || session.audioCodec != nil
        position = session.position
        var settings = initial ?? ConversionSettings()
        // A trim belongs to one file; the rest of the settings are kept from the last time.
        settings.start = nil
        settings.end = nil
        self.settings = settings
        clampFormat()
    }

    /// The formats this file can become: a video any of them, as long as it has sound for the sound-only ones.
    var formats: (video: [ConversionSettings.Format], audio: [ConversionSettings.Format]) {
        (hasVideo ? ConversionSettings.Format.video : [], hasAudio ? ConversionSettings.Format.audio : [])
    }

    private func clampFormat() {
        let all = formats.video + formats.audio
        if !all.contains(settings.format), let first = all.first { settings.format = first }
    }

    var fileExtension: String { settings.format.fileExtension(audioCodec: audioCodec) }

    /// The file the result will be, next to the original.
    var outputURL: URL {
        ConversionSettings.outputURL(for: source, extension: fileExtension) { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The video's own heights that are smaller than it, for the size menu.
    var heights: [Int] {
        guard let sourceHeight else { return [] }
        return [2160, 1440, 1080, 720, 480, 360].filter { $0 < sourceHeight }
    }

    var bitrates: [Int] { settings.format == .opus ? [96, 128, 192, 256] : [128, 192, 256, 320] }

    /// The trim, read from the two fields. Nil for a field that is empty; a problem if one cannot be read.
    var trim: (start: Double?, end: Double?, problem: String?) {
        func read(_ text: String) -> (Double?, Bool) {
            let text = text.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { return (nil, true) }
            guard let value = MediaTime.parse(text) else { return (nil, false) }
            return (value, true)
        }
        let (start, startOK) = read(startText), (end, endOK) = read(endText)
        if !startOK || !endOK { return (start, end, "Write times as 1:23 or 1:02:03.5.") }
        if let start, let end, end <= start { return (start, end, "The end comes before the start.") }
        if let start, sourceDuration > 0, start >= sourceDuration { return (start, end, "The start is past the end of the file.") }
        return (start, end, nil)
    }

    var resultDuration: Double {
        var copy = settings
        copy.start = trim.start
        copy.end = trim.end
        return copy.outputDuration(sourceDuration: sourceDuration)
    }

    var fraction: Double {
        let total = resultDuration
        return total > 0 ? min(1, written / total) : 0
    }

    /// "About 0:40 left", once there is enough to go on.
    var remainingText: String? {
        let fraction = fraction
        let elapsed = Date().timeIntervalSince(startedAt)
        guard fraction > 0.03, elapsed > 2 else { return nil }
        let left = elapsed / fraction * (1 - fraction)
        return "About \(MediaTime.format(left.rounded(.up))) left"
    }

    /// Starts writing `output`; `replacing` when the user agreed to replace a file there.
    func start(output: URL, replacing: Bool) {
        var settings = settings
        settings.start = trim.start
        settings.end = trim.end
        do {
            let job = try ConversionJob(settings: settings, input: source, output: output, replacesExisting: replacing, videoCodec: videoCodec, audioCodec: audioCodec)
            self.job = job
            written = 0
            startedAt = Date()
            stage = .running
            job.start(
                onProgress: { [weak self] seconds in self?.written = seconds },
                onEnd: { [weak self] result in
                    guard let self else { return }
                    self.job = nil
                    switch result {
                    case let .success(url): stage = .finished(url)
                    case let .failure(error) where error is CancellationError: stage = .settings
                    case let .failure(error): stage = .failed(error.localizedDescription)
                    }
                }
            )
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        job?.cancel()
    }

    /// For the run scripts: waits until the conversion is over.
    var isRunning: Bool { stage == .running }
}

struct ConvertView: View {
    @Bindable var model: ConvertModel
    var onClose: () -> Void
    var onConvert: (_ choosingLocation: Bool) -> Void
    var onOpen: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Convert “\(model.source.lastPathComponent)”")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.bottom, 14)
            switch model.stage {
            case .settings: settings
            case .running: running
            case let .finished(url): finished(url)
            case let .failed(message): failed(message)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    label("Format")
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Format", selection: $model.settings.format) {
                            if !model.formats.video.isEmpty {
                                Section("Video") {
                                    ForEach(model.formats.video) { Text($0.title).tag($0) }
                                }
                            }
                            if !model.formats.audio.isEmpty {
                                Section(model.kind == .video ? "Sound only" : "Sound") {
                                    ForEach(model.formats.audio) { Text($0.title).tag($0) }
                                }
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Text(verbatim: about(model.settings.format))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                formatOptions
                GridRow {
                    label("Part")
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            timeField("Start", text: $model.startText)
                            Text("to")
                            timeField("End", text: $model.endText)
                        }
                        Text(verbatim: model.trim.problem ?? partText)
                            .font(.callout)
                            .foregroundStyle(model.trim.problem == nil ? Color.secondary : .red)
                    }
                }
            }
            Divider().padding(.vertical, 14)
            HStack(spacing: 10) {
                Text(verbatim: model.outputURL.lastPathComponent)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Saved next to the original")
                Spacer()
                Button("Cancel", role: .cancel, action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Choose Location…") { onConvert(true) }
                    .disabled(model.trim.problem != nil)
                Button("Convert") { onConvert(false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.trim.problem != nil)
                    .help("Save next to the original file")
            }
        }
    }

    @ViewBuilder private var formatOptions: some View {
        let format = model.settings.format
        if format.takesVideoQuality {
            GridRow {
                label("Quality")
                Picker("Quality", selection: $model.settings.quality) {
                    ForEach(ConversionSettings.Quality.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        if format.takesVideoQuality || format == .movProRes, !model.heights.isEmpty {
            GridRow {
                label("Size")
                Picker("Size", selection: $model.settings.maxHeight) {
                    Text(verbatim: "Original, \(model.sourceHeight ?? 0)p").tag(Int?.none)
                    ForEach(model.heights, id: \.self) { Text(verbatim: "\($0)p").tag(Int?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        if format == .gif {
            GridRow {
                label("Width")
                Picker("Width", selection: $model.settings.gifWidth) {
                    ForEach([320, 480, 640, 800, 1024], id: \.self) { Text(verbatim: "\($0) px").tag(Int?.some($0)) }
                    Text("Original").tag(Int?.none)
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                label("Frame rate")
                Picker("Frame rate", selection: $model.settings.gifFrameRate) {
                    ForEach([10, 15, 20, 25], id: \.self) { Text(verbatim: "\($0) fps").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
        }
        if format.isLossyAudio || (format.producesVideo && !format.isRemux && format != .gif && format != .movProRes && !model.settings.removesAudio && model.hasAudio) {
            GridRow {
                label("Sound")
                Picker("Bitrate", selection: $model.settings.audioBitrate) {
                    ForEach(model.bitrates, id: \.self) { Text(verbatim: "\($0) kbit/s").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        if format.producesVideo, format != .gif, model.hasAudio {
            GridRow {
                label("")
                Toggle("Remove the sound", isOn: $model.settings.removesAudio)
            }
        }
    }

    private func timeField(_ placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: text)
                .frame(width: 84)
                .monospacedDigit()
            Button("Now") { text.wrappedValue = Self.time(model.position) }
                .controlSize(.small)
                .help("Where playback is: \(Self.time(model.position))")
        }
    }

    private var partText: String {
        let trim = model.trim
        if trim.start == nil, trim.end == nil { return "The whole file, \(MediaTime.format(model.sourceDuration))." }
        return "\(MediaTime.format(model.resultDuration)) of \(MediaTime.format(model.sourceDuration))."
    }

    /// A time with tenths when it has them, for the trim fields.
    static func time(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded()) % 10
        return MediaTime.format(seconds) + (tenths == 0 ? "" : ".\(tenths)")
    }

    private func about(_ format: ConversionSettings.Format) -> String {
        switch format {
        case .mp4H264: "Plays everywhere."
        case .mp4HEVC: "Half the size of H.264 for the same picture. Made by the Mac's own encoder, quickly."
        case .webmVP9: "For the web. Slow to make."
        case .movProRes: "For editing. Very large files."
        case .gif: "A silent loop of up to 256 colors, for a short clip."
        case .mp4Remux: "The same picture and sound in an MP4, in seconds and without loss. HEVC gets the tag Apple's apps need."
        case .mkvRemux: "Every stream as it is, subtitles too, in an MKV, in seconds and without loss."
        case .mp3: "Plays everywhere."
        case .m4aAAC: "Smaller than MP3 for the same sound. What Apple's apps use."
        case .m4aALAC: "Lossless, in Apple's format."
        case .flac: "Lossless, about half the size of WAV."
        case .wav: "Uncompressed, 16-bit."
        case .opus: "The best sound for its size."
        case .audioCopy: "The sound exactly as it is in the file, taken out without loss, as .\(model.fileExtension)."
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    // MARK: Progress and result

    private var running: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: model.fraction)
            HStack {
                Text(verbatim: "\(MediaTime.format(model.written)) of \(MediaTime.format(model.resultDuration))")
                    .monospacedDigit()
                if let left = model.remainingText {
                    Text(verbatim: "· \(left)")
                }
                Spacer()
                Button("Stop", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func finished(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(verbatim: "Saved “\(url.lastPathComponent)”, \(Self.size(of: url)).")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Open") { onOpen(url) }
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(verbatim: message).textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Back") { model.stage = .settings }
                Button("Close", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    static func size(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
