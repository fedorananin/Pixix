import Foundation

/// Speech made easier to hear than the rest of the soundtrack, for watching at night with the volume low.
///
/// A chain of FFmpeg filters that mpv runs on the sound. Several channels are mixed down to two with the center
/// channel, which carries the voices in a 5.1 or 7.1 mix, louder than the standard downmix and the surrounds
/// quieter. Then the middle of the stereo picture, where speech sits, is raised over its sides, with a little
/// presence around 3 kHz; that is `voice`. A compressor lowers what is loud and lifts the rest, so a shot no
/// longer drowns the line before it; that is `leveling`. A limiter keeps the peaks from clipping.
///
/// Last, the two channels are laid back into the layout the sound came in, front left and front right, so that
/// what leaves the chain has as many channels as what came in. mpv keeps its audio output open through a change
/// of filters only then; with a channel count of its own the chain would make it close and open the output again,
/// a gap in the sound at every switch.
///
/// Every value the sliders change is a runtime option of its filter, so it is changed with `af-command` while
/// the sound plays. mpv builds the graph again from its string after a seek or with the next file, which is why
/// the string is set again once the values settle (`filter`).
public struct DialogueBoost: Equatable, Sendable {
    public var isOn: Bool
    /// How far speech is raised over the rest, from 0 to 1.
    public var voice: Double {
        didSet { voice = Self.clamp(voice) }
    }
    /// How much loud and quiet are evened out, from 0 (not at all) to 1.
    public var leveling: Double {
        didSet { leveling = Self.clamp(leveling) }
    }

    public init(isOn: Bool = false, voice: Double = 0.5, leveling: Double = 0.5) {
        self.isOn = isOn
        self.voice = Self.clamp(voice)
        self.leveling = Self.clamp(leveling)
    }

    /// What a player starts with: off, at the middle of both sliders.
    public static let standard = DialogueBoost()

    /// The label of the filter in mpv's chain, by which commands reach it.
    public static let label = "pixixdialogue"

    // MARK: Values

    /// The middle of the stereo picture, as a gain: 1 to 2 (+6 dB).
    public var middleLevel: Double { 1 + voice }
    /// The sides of the stereo picture: 1 to 0.4 (−8 dB).
    public var sideLevel: Double { 1 - 0.6 * voice }
    /// The presence band around 3 kHz, in dB: 0 to +4.
    public var presenceGain: Double { 4 * voice }
    /// Where the compressor starts, in dB: −10 to −32.
    public var thresholdDecibels: Double { -10 - 22 * leveling }
    /// 1 (nothing is compressed) to 6.
    public var ratio: Double { 1 + 5 * leveling }
    /// The gain after the compressor, in dB: most of what it takes from the loudest parts, given back to all.
    public var makeupDecibels: Double { -thresholdDecibels * (1 - 1 / ratio) * 0.7 }

    // MARK: For mpv

    /// The chain as an entry of mpv's `af` list, with the values as they are now. `layout` is the layout of the
    /// sound as mpv names it (`audio-params/channels`), to end in; unknown, the chain ends in stereo.
    public func filter(layout: String?) -> String {
        let graph = [
            // Any layout to two channels. Float samples are not scaled down when the gains add up past 1,
            // as mpv's own downmix does not; the limiter at the end catches the peaks.
            "aresample=ochl=stereo:center_mix_level=1:surround_mix_level=0.5:lfe_mix_level=0:rematrix_maxval=1000",
            "stereotools@voice=mlev=\(Self.number(middleLevel)):slev=\(Self.number(sideLevel))",
            "equalizer@presence=f=3000:t=o:w=1.5:g=\(Self.number(presenceGain))",
            "acompressor@leveler=threshold=\(Self.number(Self.gain(thresholdDecibels))):ratio=\(Self.number(ratio))"
                + ":attack=5:release=150:knee=4:makeup=\(Self.number(Self.gain(makeupDecibels)))",
            "alimiter@limit=limit=0.89:level=0:attack=5:release=60",
        ] + (Self.ffmpegLayout(layout).map { ["aresample=ochl=\($0)"] } ?? [])
        return "@\(Self.label):lavfi=[\(graph.joined(separator: ","))]"
    }

    /// The `af-command` arguments that bring the running chain to these values without rebuilding it.
    public var commands: [[String]] {
        [
            ("stereotools@voice", "mlev", middleLevel),
            ("stereotools@voice", "slev", sideLevel),
            ("equalizer@presence", "g", presenceGain),
            ("acompressor@leveler", "threshold", Self.gain(thresholdDecibels)),
            ("acompressor@leveler", "ratio", ratio),
            ("acompressor@leveler", "makeup", Self.gain(makeupDecibels)),
        ].map { target, option, value in ["af-command", Self.label, option, Self.number(value), target] }
    }

    // MARK: Helpers

    /// mpv's name of a layout as FFmpeg reads it: the standard names are the same ("5.1(side)", "7.1"), and a
    /// layout without one is a list of speakers, "fl-fr-fc", which FFmpeg writes "FL+FR+FC". A layout with a
    /// speaker mpv does not know ("na") has no FFmpeg name.
    static func ffmpegLayout(_ layout: String?) -> String? {
        guard let layout, !layout.isEmpty else { return nil }
        guard layout.contains("-") else { return layout }
        let speakers = layout.split(separator: "-").map { $0.uppercased() }
        guard speakers.allSatisfy({ $0 != "NA" && $0.allSatisfy { $0.isLetter || $0.isNumber } }) else { return nil }
        return speakers.joined(separator: "+")
    }

    static func gain(_ decibels: Double) -> Double { pow(10, decibels / 20) }

    /// A number as FFmpeg reads it: a point for the decimals, whatever the locale.
    static func number(_ value: Double) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value) }

    private static func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0.5 }
}
