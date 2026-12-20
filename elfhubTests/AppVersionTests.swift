//
//  AppVersionTests.swift
//  elfhubTests
//
//  The app's version numbers as What's new compares them: "0.3.0" and
//  "0.3" are the same version, "0.10.0" is newer than "0.9.0", and text that
//  isn't a version reads as none, so it is never newer than anything.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AppVersionTests {

    @Test func readsDottedNumbers() throws {
        #expect(try #require(AppVersion("0.3.0")).numberParts == [0, 3])
        #expect(try #require(AppVersion("1.10.2")).numberParts == [1, 10, 2])
        #expect(try #require(AppVersion(" 2.0 ")).numberParts == [2])
        #expect(try #require(AppVersion("7")).numberParts == [7])
    }

    @Test func textThatIsNotAVersionReadsAsNone() {
        #expect(AppVersion("") == nil)
        #expect(AppVersion("   ") == nil)
        #expect(AppVersion("unknown") == nil)
        #expect(AppVersion("0.3.0-beta") == nil)
        #expect(AppVersion("0..3") == nil)
        #expect(AppVersion(".3.0") == nil)
        #expect(AppVersion("0.3.") == nil)
        #expect(AppVersion("-1.0") == nil)
        #expect(AppVersion("v0.3.0") == nil)
        #expect(AppVersion("0.٣.0") == nil)
    }

    @Test func trailingZerosDoNotMakeANewerVersion() throws {
        let threeParts = try #require(AppVersion("0.3.0"))
        let twoParts = try #require(AppVersion("0.3"))
        #expect(threeParts == twoParts)
        #expect(Set([threeParts, twoParts]).count == 1)
        #expect(!(threeParts < twoParts))
        #expect(!(twoParts < threeParts))
    }

    @Test func comparesEachNumberAsANumber() throws {
        func version(_ versionText: String) throws -> AppVersion { try #require(AppVersion(versionText)) }
        #expect(try version("0.2.0") < version("0.3.0"))
        #expect(try version("0.9.0") < version("0.10.0"))
        #expect(try version("0.3.0") < version("0.3.1"))
        #expect(try version("0.3.9") < version("1.0"))
        #expect(try version("1.0") < version("1.0.1"))
        #expect(try !(version("1.0.1") < version("1.0")))
    }

    @Test func aBuildNotMadeByTheReleaseScriptIsTheDevelopmentVersion() {
        // Xcode and contributor builds carry the project's MARKETING_VERSION,
        // 0.0.0; scripts/release.sh passes the real one on the command line.
        #expect(AppVersion.developmentBuildVersionText == "0.0.0")
        #expect(AppVersion(AppVersion.developmentBuildVersionText)?.isDevelopmentBuild == true)
        #expect(AppVersion("0.3.0")?.isDevelopmentBuild == false)
    }
}
