import Foundation
import PixixMedia
import Testing

@Suite struct SeekStepTests {
    @Test func theStandardIsOnePercent() {
        #expect(SeekStep.standard == .percent(1))
        #expect(SeekStep.choices.first == .standard)
    }

    @Test func aShareOfTheLength() {
        // A two-hour film: 72 seconds a press.
        #expect(SeekStep.percent(1).seconds(in: 7200) == 72)
        #expect(SeekStep.percent(10).seconds(in: 600) == 60)
    }

    @Test func aShortClipStillMovesASecond() {
        #expect(SeekStep.percent(1).seconds(in: 12) == 1)
    }

    @Test func anUnknownLengthMovesFiveSeconds() {
        #expect(SeekStep.percent(5).seconds(in: 0) == 5)
    }

    @Test func secondsAreSecondsWhateverTheLength() {
        #expect(SeekStep.seconds(15).seconds(in: 7200) == 15)
        #expect(SeekStep.seconds(15).seconds(in: 0) == 15)
    }

    @Test func survivesTheTripThroughPreferences() throws {
        for step in SeekStep.choices {
            let data = try JSONEncoder().encode(step)
            #expect(try JSONDecoder().decode(SeekStep.self, from: data) == step)
        }
    }
}
