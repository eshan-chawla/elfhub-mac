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

/// A review whose first answer waits until the test lets it go; later ones answer at once.
@MainActor
final class GatedReviewAnswers {
    private(set) var reviewCount = 0
    private var gate: CheckedContinuation<Void, Never>?
    private let answers: [String]
    init(answers: [String]) { self.answers = answers }

    func nextAnswer() async -> String {
        reviewCount += 1
        let answerIndex = reviewCount - 1
        if answerIndex == 0 { await withCheckedContinuation { gate = $0 } }
        return answers[min(answerIndex, answers.count - 1)]
    }

    func release() { gate?.resume(); gate = nil }
}
