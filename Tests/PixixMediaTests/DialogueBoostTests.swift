import Foundation
import PixixMedia
import Testing

@Suite struct DialogueBoostTests {
    @Test func startsOffAtTheMiddle() {
        let boost = DialogueBoost.standard
        #expect(!boost.isOn)
        #expect(boost.voice == 0.5)
        #expect(boost.leveling == 0.5)
    }

    @Test func bothSlidersAtZeroChangeNothingButTheDownmix() {
        let boost = DialogueBoost(isOn: true, voice: 0, leveling: 0)
        #expect(boost.middleLevel == 1)
        #expect(boost.sideLevel == 1)
        #expect(boost.presenceGain == 0)
        #expect(boost.ratio == 1)
        #expect(abs(boost.makeupDecibels) < 0.0001)
    }

    @Test func theFullestSetting() {
        let boost = DialogueBoost(isOn: true, voice: 1, leveling: 1)
        #expect(boost.middleLevel == 2)
        #expect(abs(boost.sideLevel - 0.4) < 0.0001)
        #expect(boost.thresholdDecibels == -32)
        #expect(boost.ratio == 6)
        // The loudest part loses 26.7 dB; 70% of that comes back to everything.
        #expect(abs(boost.makeupDecibels - 18.67) < 0.01)
    }

    @Test func moreLevelingLiftsMore() {
        let steps = stride(from: 0.0, through: 1.0, by: 0.1).map { DialogueBoost(leveling: $0).makeupDecibels }
        #expect(steps == steps.sorted())
    }

    @Test func slidersStayInRange() {
        var boost = DialogueBoost(voice: 3, leveling: -1)
        #expect(boost.voice == 1)
        #expect(boost.leveling == 0)
        boost.voice = -0.5
        boost.leveling = .nan
        #expect(boost.voice == 0)
        #expect(boost.leveling == 0.5)
    }

    @Test func theFilterCarriesTheValues() {
        let filter = DialogueBoost(isOn: true, voice: 1, leveling: 0).filter(layout: "5.1")
        #expect(filter.hasPrefix("@pixixdialogue:lavfi=["))
        #expect(filter.hasSuffix("]"))
        #expect(filter.contains("ochl=stereo"))
        #expect(filter.contains("stereotools@voice=mlev=2.0000:slev=0.4000"))
        #expect(filter.contains("acompressor@leveler=threshold=0.3162:ratio=1.0000"))
        #expect(filter.contains("makeup=1.0000"))
        // Brackets inside would end mpv's quoting early.
        #expect(!filter.dropFirst(22).dropLast().contains("]"))
    }

    @Test func theChainEndsInTheLayoutItBeganIn() {
        let boost = DialogueBoost(isOn: true)
        // So many channels out as in, or mpv opens its audio output again: a gap at every switch.
        #expect(boost.filter(layout: "5.1(side)").hasSuffix(",aresample=ochl=5.1(side)]"))
        #expect(boost.filter(layout: "stereo").hasSuffix(",aresample=ochl=stereo]"))
        #expect(boost.filter(layout: "fl-fr-fc-lfe-bl-br-sl-sr-tfl-tfr").hasSuffix(",aresample=ochl=FL+FR+FC+LFE+BL+BR+SL+SR+TFL+TFR]"))
        // Not known: stereo, from the downmix at the start.
        #expect(boost.filter(layout: nil).hasSuffix("level=0:attack=5:release=60]"))
        #expect(boost.filter(layout: "fl-fr-na").hasSuffix("level=0:attack=5:release=60]"))
        // The mixdown at the start is to two channels whatever comes in.
        #expect(boost.filter(layout: "7.1").contains("[aresample=ochl=stereo:"))
    }

    @Test func commandsReachEveryValueTheSlidersMove() {
        let boost = DialogueBoost(isOn: true, voice: 0.25, leveling: 0.75)
        let commands = boost.commands
        #expect(commands.allSatisfy { $0.count == 5 && $0[0] == "af-command" && $0[1] == DialogueBoost.label })
        let options = Set(commands.map { "\($0[4]) \($0[2])" })
        #expect(options == [
            "stereotools@voice mlev", "stereotools@voice slev", "equalizer@presence g",
            "acompressor@leveler threshold", "acompressor@leveler ratio", "acompressor@leveler makeup",
        ])
        // Every target is a filter of the chain itself.
        for command in commands { #expect(boost.filter(layout: nil).contains("\(command[4])=")) }
        #expect(commands.first { $0[2] == "mlev" }?[3] == "1.2500")
    }
}
