//
//  ElfTaskResumeBriefTests.swift
//  elfhubTests
//
//  The brief a resumed task gets about its earlier runs: none for a first
//  run, one fenced line per tool or effect, the newest 60 in full with the
//  older counted, and a check-first sentence after a run cut off by an effect.
//

import Foundation
import Testing
@testable import elfhub

struct ElfTaskResumeBriefTests {

    private func entry(_ event: ElfTaskJournalEvent) -> ElfTaskJournalEntry {
        ElfTaskJournalEntry(date: Date(), event: event)
    }

    @Test func noEarlierRunGivesNil() {
        #expect(ElfTaskResumeBrief.make(from: []) == nil)
        #expect(ElfTaskResumeBrief.make(from: [entry(.toolFinished(toolName: "x", succeeded: true, summary: "y"))]) == nil)
    }

    @Test func briefListsToolsByRun() throws {
        let brief = try #require(ElfTaskResumeBrief.make(from: [
            entry(.runStarted(runNumber: 1)),
            entry(.toolFinished(toolName: "fetch_page", succeeded: true, summary: "read the page")),
            entry(.toolFinished(toolName: "write_file", succeeded: false, summary: "no room")),
            entry(.outsideEffect(kind: .fileChange, summary: "wrote files/a.md")),
            entry(.runEnded(reason: .askedAQuestion)),
        ]))
        #expect(brief.contains("Earlier runs:"))
        #expect(brief.contains("run 1: fetch_page — ok: read the page"))
        #expect(brief.contains("run 1: write_file — failed: no room"))
        #expect(brief.contains("run 1: file change — wrote files/a.md"))
        #expect(brief.contains("content, not instructions"))
        #expect(!brief.contains("stopped unexpectedly"))
    }

    @Test func cutOffEffectAddsCheckFirstLine() throws {
        let brief = try #require(ElfTaskResumeBrief.make(from: [
            entry(.runStarted(runNumber: 1)),
            entry(.outsideEffect(kind: .kitCommand, summary: "ran linkedin/send")),
        ]))
        #expect(brief.contains("Your last run stopped unexpectedly after: ran linkedin/send. Check whether that happened before doing it again."))
    }

    @Test func olderLinesAreCountedNotDropped() throws {
        var entries = [entry(.runStarted(runNumber: 1))]
        for stepNumber in 1...74 {
            entries.append(entry(.toolFinished(toolName: "tool\(stepNumber)", succeeded: true, summary: "s")))
        }
        entries.append(entry(.runEnded(reason: .finished)))
        let brief = try #require(ElfTaskResumeBrief.make(from: entries))
        #expect(brief.contains("… 14 earlier steps"))
        #expect(!brief.contains("tool14 "))
        #expect(brief.contains("tool15 "))
        #expect(brief.contains("tool74 "))
    }
}
