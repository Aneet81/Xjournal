import Testing
@testable import MirrorJournal

struct TranscriptAccumulatorTests {
    @Test func shorterPartialResultCannotEraseCapturedText() {
        let result = TranscriptAccumulator.merge(
            existing: "I studied for two hours",
            candidate: "I studied"
        )

        #expect(result == "I studied for two hours")
    }

    @Test func laterWordsAreAppendedWithoutRemovingEarlierWords() {
        let result = TranscriptAccumulator.merge(
            existing: "I studied for",
            candidate: "I studied for two focused hours"
        )

        #expect(result == "I studied for two focused hours")
    }
}
