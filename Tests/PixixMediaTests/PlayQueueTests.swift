import Foundation
import PixixMedia
import Testing

private func files(_ names: String...) -> [URL] {
    names.map { URL(fileURLWithPath: "/music/\($0)") }
}

@Suite struct PlayQueueTests {
    @Test func oneFileIsNotAPlaylist() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a.mp3"))
        #expect(queue.current?.lastPathComponent == "a.mp3")
        #expect(!queue.isPlaylist)
        // Next and Previous are the folder's business, and the end of the file is the end.
        #expect(queue.next() == nil)
        #expect(queue.previous() == nil)
        #expect(queue.advance() == .stop)
    }

    @Test func steppingThroughTheFolderReplacesTheOneFile() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a.mp3"))
        queue.replaceCurrent(with: files("b.mp3")[0])
        #expect(queue.items == files("b.mp3"))
        #expect(queue.current?.lastPathComponent == "b.mp3")
    }

    @Test func addingFilesMakesAPlaylist() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a.mp3"))
        #expect(queue.append(files("b.mp3", "c.mp3", "a.mp3")) == 2)
        #expect(queue.isPlaylist)
        #expect(queue.next()?.lastPathComponent == "b.mp3")
        #expect(queue.advance() == .play(files("c.mp3")[0]))
        // The last file ends the playlist unless it repeats.
        #expect(queue.advance() == .stop)
        queue.repeatMode = .all
        #expect(queue.advance() == .play(files("a.mp3")[0]))
    }

    @Test func buttonsGoRoundTheEnds() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a", "b", "c"))
        #expect(queue.previous()?.lastPathComponent == "c")
        #expect(queue.next()?.lastPathComponent == "a")
    }

    @Test func repeatOneReplaysAndRepeatAllLoopsASingleFile() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a", "b"))
        queue.repeatMode = .one
        #expect(queue.advance() == .replay)
        #expect(queue.current?.lastPathComponent == "a")
        queue.open(files("solo"))
        queue.repeatMode = .all
        #expect(queue.advance() == .replay)
    }

    @Test func removingTheFileBeingPlayedKeepsItsPlace() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a", "b", "c", "d"))
        _ = queue.next()  // b
        queue.remove(at: IndexSet([1]))
        // Still playing b, which now sits where it was so that Next gives c.
        #expect(queue.current?.lastPathComponent == "b")
        #expect(queue.next()?.lastPathComponent == "c")
        queue.remove(at: IndexSet(integersIn: 0..<queue.items.count))
        #expect(queue.items.map(\.lastPathComponent) == ["c"])
    }

    @Test func movingKeepsTheCurrentFile() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a", "b", "c"))
        _ = queue.next()  // b
        queue.move(from: IndexSet([0]), to: 3)
        #expect(queue.items.map(\.lastPathComponent) == ["b", "c", "a"])
        #expect(queue.current?.lastPathComponent == "b")
        #expect(queue.index == 0)
    }

    @Test func clearLeavesTheFileBeingPlayed() {
        var queue = PlayQueue(seed: 1)
        queue.open(files("a", "b", "c"))
        queue.select(2)
        queue.clear()
        #expect(queue.items.map(\.lastPathComponent) == ["c"])
        #expect(!queue.isPlaylist)
    }

    @Test func shufflePlaysEveryFileOncePerRound() {
        var queue = PlayQueue(seed: 42)
        queue.open(files("a", "b", "c", "d", "e"))
        queue.shuffle = true
        var played = [queue.current!.lastPathComponent]
        for _ in 0..<4 {
            guard case let .play(url) = queue.advance() else { Issue.record("stopped early"); return }
            played.append(url.lastPathComponent)
        }
        #expect(Set(played) == ["a", "b", "c", "d", "e"])
        #expect(queue.advance() == .stop)
        // With Repeat a new round starts, and not with the file that just played.
        queue.repeatMode = .all
        let last = queue.current
        guard case let .play(next) = queue.advance() else { Issue.record("did not go round"); return }
        #expect(next != last)
    }

    @Test func theSameSeedShufflesTheSameWay() {
        func order(seed: UInt64) -> [String] {
            var queue = PlayQueue(seed: seed)
            queue.open(files("a", "b", "c", "d", "e", "f"))
            queue.shuffle = true
            return (0..<5).compactMap { _ in queue.next()?.lastPathComponent }
        }
        #expect(order(seed: 7) == order(seed: 7))
    }
}

@Suite struct MediaKindTests {
    @Test func kindsByExtension() {
        #expect(MediaKind(url: URL(fileURLWithPath: "/a/film.MKV")) == .video)
        #expect(MediaKind(url: URL(fileURLWithPath: "/a/song.flac")) == .audio)
        #expect(MediaKind(url: URL(fileURLWithPath: "/a/picture.jpg")) == nil)
        #expect(MediaKind.videoExtensions.isDisjoint(with: MediaKind.audioExtensions))
    }

    @Test func timesAreWrittenAsPlayersDo() {
        #expect(MediaTime.format(7) == "0:07")
        #expect(MediaTime.format(205.9) == "3:25")
        #expect(MediaTime.format(3723) == "1:02:03")
        #expect(MediaTime.format(65, showingHoursFor: 4000) == "0:01:05")
        #expect(MediaTime.format(.nan) == "0:00")
    }

    @Test func timesAreRead() {
        #expect(MediaTime.parse("90") == 90)
        #expect(MediaTime.parse("1:30") == 90)
        #expect(MediaTime.parse("1:02:03") == 3723)
        #expect(MediaTime.parse("0:01.5") == 1.5)
        #expect(MediaTime.parse("1:75") == nil)
        #expect(MediaTime.parse("x") == nil)
    }
}

@Suite struct AudioCodecNameTests {
    @Test func namesReadAsWritten() {
        #expect(audioCodecName("flac") == "FLAC")
        #expect(audioCodecName("pcm_s16le") == "PCM 16-bit")
        #expect(audioCodecName("pcm_s24be") == "PCM 24-bit")
        #expect(audioCodecName("pcm_f32le") == "PCM 32-bit float")
        #expect(audioCodecName("pcm_u8") == "PCM 8-bit")
        #expect(audioCodecName("pcm_mulaw") == "PCM")
    }
}

@Suite struct PlayerEventTests {
    @Test func eventsSurviveTheTripAsJSON() {
        let events: [PlayerEvent] = [
            .property("time-pos", .number(12.5)),
            .property("pause", .flag(true)),
            .property("media-title", .string("Song")),
            .property("track-list", .list([.map(["id": .number(1), "type": .string("audio"), "selected": .flag(true)])])),
            .property("duration", .none),
            .fileLoaded,
            .endFile(reason: "error", error: "unknown format"),
            .failure("no"),
        ]
        for event in events {
            #expect(PlayerEvent(json: event.json) == event)
        }
    }

    @Test func valuesReadAsWhatIsAsked() {
        #expect(PlayerValue.string("yes").bool == true)
        #expect(PlayerValue.number(3).string == "3")
        #expect(PlayerValue.number(2.5).int == 2)
        #expect(PlayerValue.map(["w": .number(4)])["w"].double == 4)
        #expect(PlayerValue.none["anything"] == .none)
    }
}
