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

    @Test func finalizedSpeechRemainsWhileTheNextSegmentIsPartial() {
        var transcript = SpeechSessionTranscript()
        transcript.updatePartial("First thought")
        transcript.commitPartial()
        transcript.updatePartial("second thought")

        #expect(transcript.text == "First thought second thought")
    }

    @Test func shorterReplacementPartialCannotEraseCommittedSegments() {
        var transcript = SpeechSessionTranscript()
        transcript.updatePartial("A complete first sentence")
        transcript.commitPartial()
        transcript.updatePartial("New words that may change")
        transcript.updatePartial("New words")

        #expect(transcript.text == "A complete first sentence New words that may change")
    }

    @Test func emptyFinalizationDoesNotDuplicateText() {
        var transcript = SpeechSessionTranscript()
        transcript.updatePartial("Keep this once")
        transcript.commitPartial()
        transcript.commitPartial()

        #expect(transcript.text == "Keep this once")
    }
}
