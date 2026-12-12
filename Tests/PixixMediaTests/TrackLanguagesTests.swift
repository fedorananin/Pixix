import Foundation
import PixixMedia
import Testing

@Suite struct TrackLanguagesTests {
    @Test func theFileDecidesByDefault() {
        #expect(TrackLanguages().mpvOptions.isEmpty)
    }

    @Test func audioLanguageAlone() {
        #expect(TrackLanguages(audio: "ru").mpvOptions == ["alang=ru"])
    }

    @Test func subtitlesInALanguageSkipThoseMatchingTheSoundUnlessAsked() {
        let skipping = TrackLanguages(audio: "en", subtitles: .language("ru"))
        #expect(skipping.mpvOptions == ["alang=en", "slang=ru", "subs-with-matching-audio=no"])
        let showing = TrackLanguages(subtitles: .language("ru"), subtitlesWithMatchingAudio: true)
        #expect(showing.mpvOptions == ["slang=ru", "subs-with-matching-audio=yes"])
    }

    @Test func subtitlesOff() {
        #expect(TrackLanguages(subtitles: .off).mpvOptions == ["sid=no"])
    }

    @Test func aCodeCannotBreakTheListOfOptions() {
        // The options are joined with commas; a stray one would start another option.
        let languages = TrackLanguages(audio: "ru,start=99", subtitles: .language("pt-BR"))
        #expect(languages.mpvOptions == ["alang=rustart", "slang=pt-br", "subs-with-matching-audio=no"])
        #expect(TrackLanguages(audio: " ,= ").mpvOptions.isEmpty)
    }

    @Test func survivesTheTripThroughPreferences() throws {
        for value in [TrackLanguages(), TrackLanguages(audio: "ru", subtitles: .off),
                      TrackLanguages(audio: "en", subtitles: .language("ru"), subtitlesWithMatchingAudio: true)] {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(TrackLanguages.self, from: data) == value)
        }
    }
}
