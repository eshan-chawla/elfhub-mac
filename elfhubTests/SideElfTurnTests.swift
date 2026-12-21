//
//  SideElfTurnTests.swift
//  elfhubTests
//
//  A side elf called by name answers the turn itself: with its own folder,
//  its own role and round cap, and a shorter history in which other
//  speakers' replies are marked with their names.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct SideElfTurnTests {

    private func elf(_ elfIdentifier: String, _ name: String) -> Elf {
        Elf(
            id: elfIdentifier,
            home: ElfHome(directory: URL(fileURLWithPath: "/tmp/side-elf-turn-tests/\(elfIdentifier)")),
            configuration: ElfConfiguration(identity: .init(name: name))
        )
    }

    @Test func everyElfWorksInItsOwnFolderWithTheSameRoleAndRounds() {
        let mainElf = elf("main", "Pip")
        let juniper = elf("juniper", "Juniper")
        let sideElfTurnSetup = CompanionTurnPipeline.elfTurnSetup(speakingElf: juniper, mainElf: mainElf)
        #expect(sideElfTurnSetup.elf?.id == "juniper")
        #expect(sideElfTurnSetup.role == .foreground)
        #expect(sideElfTurnSetup.maximumModelRounds == 3)
        let mainTurnSetup = CompanionTurnPipeline.elfTurnSetup(speakingElf: nil, mainElf: mainElf)
        #expect(mainTurnSetup.elf?.id == "main")
        #expect(mainTurnSetup.role == .foreground)
        #expect(mainTurnSetup.maximumModelRounds == 3)
        #expect(CompanionTurnPipeline.elfTurnSetup(speakingElf: mainElf, mainElf: mainElf).role == .foreground)
    }
}
