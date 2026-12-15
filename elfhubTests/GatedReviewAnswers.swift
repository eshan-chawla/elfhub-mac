//
//  GatedReviewAnswers.swift
//  elfhubTests
//
//  A stand-in for a kit check's language model whose first review waits
//  until the test lets it go, so a test can change a kit's files or start
//  more checks while that review runs. In a file of its own so any kit
//  test can gate a review the same way. No real sleeps: the test holds the
//  gate.
//

import Testing
@testable import elfhub

/// A review whose first answer waits until the test lets it go; later ones answer at once.
@MainActor
final class GatedReviewAnswers {
    private(set) var reviewCount = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var answers: [String]
    init(answers: [String]) { self.answers = answers }

    /// Whether the first review is waiting for the test to let it go.
    var isWaiting: Bool { gate != nil }

    func nextAnswer() async -> String {
        reviewCount += 1
        let answerIndex = reviewCount - 1
        if answerIndex == 0 { await withCheckedContinuation { gate = $0 } }
        return answers[min(answerIndex, answers.count - 1)]
    }

    func release() { gate?.resume(); gate = nil }

    /// Lets the first review go with `firstAnswer` in place of the one given at the start.
    func release(answeringFirstWith firstAnswer: String) {
        answers[0] = firstAnswer
        release()
    }
}

/// A kit check's reviewer whose first review waits until the test answers it with a verdict; later reviews answer
/// `laterVerdict` at once. Every answer gives `reason`.
@MainActor
final class GatedKitReview {
    /// The reason every answer gives: distinctive, so a test can find it inside the fence a refused save puts it in.
    static let reason = "the gated review said no"

    private let reviewAnswers: GatedReviewAnswers

    init(laterVerdict: String = "pass") {
        // The first answer is a stand-in until `answer(verdict:)` gives the real one.
        reviewAnswers = GatedReviewAnswers(answers: [
            Self.modelAnswer(verdict: "not answered yet"),
            Self.modelAnswer(verdict: laterVerdict),
        ])
    }

    var reviewer: KitModelReviewer {
        let reviewAnswers = reviewAnswers
        return KitModelReviewer(modelName: "gated test model") { _ in await reviewAnswers.nextAnswer() }
    }

    var askedCount: Int { reviewAnswers.reviewCount }
    var isWaiting: Bool { reviewAnswers.isWaiting }

    func answer(verdict: String) {
        reviewAnswers.release(answeringFirstWith: Self.modelAnswer(verdict: verdict))
    }

    private static func modelAnswer(verdict: String) -> String {
        #"{"verdict":"\#(verdict)","reason":"\#(reason)"}"#
    }
}

/// Yields until `condition` holds: at most 10,000 times, with no clock (each yield lets the jobs already queued on the
/// main actor run). Records an issue when it never holds, rather than letting the test go on as if it had.
@MainActor
func yieldUntil(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    if !condition() {
        Issue.record("the condition never held after 10,000 yields")
    }
}
