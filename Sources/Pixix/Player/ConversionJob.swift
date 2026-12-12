import Foundation
import PixixMedia

/// One run of the ffmpeg command the app carries, writing a converted file.
///
/// ffmpeg writes to a hidden file beside the result, which takes the result's name only once ffmpeg has finished
/// without an error. A cancelled or failed run leaves nothing behind, and a half-written file never sits under
/// the name the user will look for.
final class ConversionJob: @unchecked Sendable {
    enum Failure: LocalizedError {
        case noConverter
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noConverter: "The converter is missing from the app. Build Pixix with Scripts/build-app.sh."
            case let .failed(message): message
            }
        }
    }

    /// The ffmpeg inside the app, or nil when the app was built without it.
    static var converterURL: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Jobs still running, so that quitting the app can stop them instead of leaving ffmpeg behind.
    @MainActor private static var running: [ObjectIdentifier: ConversionJob] = [:]

    let output: URL
    /// True when the user chose `output` in a save panel and agreed there to replace a file of that name.
    let replacesExisting: Bool
    private let process = Process()
    private let lock = NSLock()
    private var progress = ConversionProgress()
    private var errorText = ""
    private var cancelled = false
    private let temporary: URL

    init(settings: ConversionSettings, input: URL, output: URL, replacesExisting: Bool, videoCodec: String?, audioCodec: String?) throws {
        guard let converter = Self.converterURL else { throw Failure.noConverter }
        self.output = output
        self.replacesExisting = replacesExisting
        // Hidden, and with the result's extension, by which ffmpeg picks the kind of file to write.
        let name = ".\(output.deletingPathExtension().lastPathComponent).converting-\(UUID().uuidString.prefix(8)).\(output.pathExtension)"
        temporary = output.deletingLastPathComponent().appendingPathComponent(name)
        process.executableURL = converter
        process.arguments = settings.arguments(input: input, output: temporary, videoCodec: videoCodec, audioCodec: audioCodec)
        process.standardInput = FileHandle.nullDevice
    }

    /// Starts ffmpeg. `onProgress` gets the seconds of the result written so far; `onEnd` the finished file
    /// or the error, on the main thread both.
    @MainActor
    func start(onProgress: @escaping @MainActor (Double) -> Void, onEnd: @escaping @MainActor (Result<URL, Error>) -> Void) {
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let written = lock.withLock {
                progress.feed(String(decoding: data, as: UTF8.self))
                return progress.written
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onProgress(written) } }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            guard !data.isEmpty else { return }
            lock.withLock {
                // The last few lines are what explains a failure; ffmpeg can say a lot before that.
                errorText = String((errorText + String(decoding: data, as: UTF8.self)).suffix(2000))
            }
        }
        process.terminationHandler = { [weak self] process in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            let result = finish(status: process.terminationStatus)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Self.running[ObjectIdentifier(self)] = nil
                    onEnd(result)
                }
            }
        }
        do {
            try process.run()
            Self.running[ObjectIdentifier(self)] = self
        } catch {
            onEnd(.failure(error))
        }
    }

    func cancel() {
        lock.withLock { cancelled = true }
        if process.isRunning { process.terminate() }
    }

    /// Stops every conversion, for when the app quits.
    @MainActor static func cancelAll() {
        for job in running.values {
            job.cancel()
            job.process.waitUntilExit()
            try? FileManager.default.removeItem(at: job.temporary)
        }
        running = [:]
    }

    private func finish(status: Int32) -> Result<URL, Error> {
        let (wasCancelled, message) = lock.withLock { (cancelled, errorText) }
        let files = FileManager.default
        guard status == 0, !wasCancelled else {
            try? files.removeItem(at: temporary)
            if wasCancelled { return .failure(CancellationError()) }
            let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let reason = lines.suffix(2).joined(separator: " ")
            return .failure(Failure.failed(reason.isEmpty ? "The converter stopped with code \(status)." : reason))
        }
        do {
            var destination = output
            if files.fileExists(atPath: output.path) {
                if replacesExisting {
                    _ = try files.replaceItemAt(output, withItemAt: temporary)
                    return .success(output)
                }
                // A file of that name appeared while this one was being written.
                destination = ConversionSettings.outputURL(
                    for: output, extension: output.pathExtension, exists: { files.fileExists(atPath: $0.path) }
                )
            }
            try files.moveItem(at: temporary, to: destination)
            return .success(destination)
        } catch {
            try? files.removeItem(at: temporary)
            return .failure(error)
        }
    }
}
