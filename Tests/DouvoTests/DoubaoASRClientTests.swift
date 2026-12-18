import XCTest
@testable import Douvo

final class DoubaoASRClientTests: XCTestCase {
    func testTouristLimitIsRecognizedAsAuthenticationFailure() {
        XCTAssertTrue(
            DoubaoASRClient.isAuthLikeError(
                code: 710022013,
                message: "tourist reach limited"
            )
        )
    }

    func testUnrelatedServerErrorIsNotRecognizedAsAuthenticationFailure() {
        XCTAssertFalse(
            DoubaoASRClient.isAuthLikeError(
                code: 710020702,
                message: "server processing timeout"
            )
        )
    }

    @MainActor
    func testWebQuietCompletionUsesInitialSafetyWindowBeforeFirstPostStopResult() {
        let initial = TranscriptionManager.quietCompletionInterval(
            awaitingFinalResult: true,
            activeProviders: ["web"],
            finishedProviders: [],
            failedProviders: [],
            receivedPostStopWebResult: false
        )
        XCTAssertEqual(initial, TranscriptionManager.initialStopQuietInterval)

        let postResult = TranscriptionManager.quietCompletionInterval(
            awaitingFinalResult: true,
            activeProviders: ["web"],
            finishedProviders: [],
            failedProviders: [],
            receivedPostStopWebResult: true
        )
        XCTAssertEqual(postResult, TranscriptionManager.postResultQuietInterval)
    }

    @MainActor
    func testExplicitFinalizationAndBageshuoProvidersAreNotCutShortByPostResultWindow() {
        XCTAssertNil(
            TranscriptionManager.quietCompletionInterval(
                awaitingFinalResult: true,
                activeProviders: ["android", "web"],
                finishedProviders: [],
                failedProviders: [],
                receivedPostStopWebResult: true
            )
        )
        XCTAssertNil(
            TranscriptionManager.quietCompletionInterval(
                awaitingFinalResult: true,
                activeProviders: ["chatterfly"],
                finishedProviders: [],
                failedProviders: [],
                receivedPostStopWebResult: false
            )
        )
        XCTAssertEqual(
            TranscriptionManager.quietCompletionInterval(
                awaitingFinalResult: true,
                activeProviders: ["bageshuo"],
                finishedProviders: [],
                failedProviders: [],
                receivedPostStopWebResult: false
            ),
            TranscriptionManager.initialStopQuietInterval
        )
        XCTAssertEqual(
            TranscriptionManager.quietCompletionInterval(
                awaitingFinalResult: true,
                activeProviders: ["android", "web"],
                finishedProviders: ["android"],
                failedProviders: [],
                receivedPostStopWebResult: true
            ),
            TranscriptionManager.postResultQuietInterval
        )
    }
}
