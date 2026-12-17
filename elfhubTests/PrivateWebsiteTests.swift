//
//  PrivateWebsiteTests.swift
//  elfhubTests
//
//  Private websites (banks, patient portals, password vaults): a site and
//  its subdomains match, look-alikes don't, patient-portal hosts like
//  mychart.<hospital>.org match by name, and acting on one is always the
//  user's own step.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct PrivateWebsiteTests {

    private let domains = PrivateWebsiteList.defaultPrivateWebsiteDomains

    @Test func aPrivateSiteAndItsSubdomainsMatchButLookAlikesDont() {
        #expect(PrivateWebsiteList.isPrivate(host: "chase.com", domains: domains))
        #expect(PrivateWebsiteList.isPrivate(host: "secure.Chase.com", domains: domains))
        #expect(!PrivateWebsiteList.isPrivate(host: "notchase.com", domains: domains))
        #expect(!PrivateWebsiteList.isPrivate(host: "chase.com.example.net", domains: domains))
        #expect(!PrivateWebsiteList.isPrivate(host: "bankrate.com", domains: domains))
        #expect(!PrivateWebsiteList.isPrivate(host: nil, domains: domains))
        #expect(PrivateWebsiteList.isPrivate(host: "my.clinic-example.org", domains: domains + ["clinic-example.org"]))
    }

    @Test func patientPortalsMatchByTheirName() {
        #expect(PrivateWebsiteList.isPrivate(host: "mychart.clevelandclinic.org", domains: domains))
        #expect(PrivateWebsiteList.isPrivate(host: "patientportal.example-hospital.com", domains: domains))
        #expect(!PrivateWebsiteList.isPrivate(host: "mychartblog.com", domains: domains))
    }

    @Test func theGuardIsOnByDefaultAndSwitchingItOffStopsEveryCheck() {
        let userDefaultsSuiteName = "private-websites-\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        defer { userDefaults.removePersistentDomain(forName: userDefaultsSuiteName) }
        let privateWebsiteList = PrivateWebsiteList(userDefaults: userDefaults)
        #expect(privateWebsiteList.isGuardEnabled)
        #expect(privateWebsiteList.isPrivate(host: "chase.com"))

        privateWebsiteList.setGuardEnabled(false)
        #expect(!privateWebsiteList.isPrivate(host: "chase.com"))
        #expect(!PrivateWebsiteList(userDefaults: userDefaults).isGuardEnabled)

        privateWebsiteList.setGuardEnabled(true)
        #expect(privateWebsiteList.isPrivate(host: "chase.com"))
    }

    @Test func actingOnAPrivateWebsiteIsTheUsersStep() {
        let decision = ConsentPolicy.evaluate(ScreenActionConsentContext(
            action: .click(screenshotPixel: CGPoint(x: 1, y: 1), label: "transfer", screenNumber: nil),
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.google.Chrome",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: "click transfer",
            isTargetWebsitePrivate: true
        ))
        guard case .usersStep = decision else {
            Issue.record("acting on a private website should be the user's step, got \(decision)")
            return
        }
    }

    @Test func aWindowWhoseScanStoppedBeforeItsPageCannotBeToldApart() {
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [(["example.com"], false), ([], false)], allWindowsWereScanned: true
        ) == .hosts(["example.com"]))
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [(["public-sidebar.example"], true)], allWindowsWereScanned: true
        ) == .couldNotTell)
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [(["example.com"], false), ([], true)], allWindowsWereScanned: true
        ) == .couldNotTell)
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [(["example.com"], false)], allWindowsWereScanned: false
        ) == .couldNotTell)
    }

    @Test func aFailedBrowserMetadataReadLeavesTheBrowserUnchecked() {
        // An unreadable role or child list need not leave elements queued.
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [([], false)],
            allWindowsWereScanned: true,
            allVisitedBrowserMetadataWasReadable: false
        ) == .couldNotTell)
        // A readable sidebar does not make an unreadable main page safe.
        #expect(AccessibilityElementLocator.pageHostsScan(
            windowScans: [(["example.com"], false)],
            allWindowsWereScanned: true,
            allVisitedBrowserMetadataWasReadable: false
        ) == .couldNotTell)
    }

    @Test func aBrowserThatCouldNotBeCheckedIsLeftOutLikeAPrivateOne() {
        let leftOut = PrivateWebsiteList.browserProcessesToLeaveOut(
            scansByProcessIdentifier: [
                11: .hosts(["en.wikipedia.org"]), 12: .hosts(["en.wikipedia.org", "mybank.example"]),
                13: .couldNotTell, 14: .hosts([])
            ],
            isPrivateHost: { $0 == "mybank.example" }
        )
        #expect(leftOut == [12, 13])
    }

    @Test func aBrowserThatCouldNotBeReadIsLeftOutOnlyWhereItHasAWindow() {
        #expect(CompanionScreenCaptureUtility.labelNote(
            uncheckedBrowserProcessIdentifiers: [13], processIdentifiersWithWindowOnCapturedDisplay: [11]
        ).isEmpty)
        #expect(CompanionScreenCaptureUtility.labelNote(
            uncheckedBrowserProcessIdentifiers: [13], processIdentifiersWithWindowOnCapturedDisplay: [11, 13]
        ) == PrivateWebsiteList.browsersLeftOutUncheckedLabelNote)
    }

    @Test func onlyHTTPAndHTTPSAddressesHaveAPageHost() {
        #expect(AccessibilityElementLocator.pageHost(of: URL(string: "https://mybank.example/login")) == "mybank.example")
        #expect(AccessibilityElementLocator.pageHost(of: URL(string: "http://example.com")) == "example.com")
        for address in [
            "blob:https://mybank.example/123",
            "blob://mybank.example/123",
            "filesystem:https://mybank.example/temporary",
            "view-source:https://mybank.example",
            "file:///profile.html"
        ] {
            #expect(AccessibilityElementLocator.pageHost(of: URL(string: address)) == nil)
        }
    }

    /// Each id as the browser's Homebrew cask names it (its preferences, saved state or quit id), so a private
    /// website open in one of them is checked too.
    @Test(arguments: [
        "com.duckduckgo.macos.browser",               // DuckDuckGo
        "org.mozilla.nightly",                        // Firefox Nightly
        "org.torproject.torbrowser",                  // Tor Browser
        "io.gitlab.librewolf-community.librewolf",    // LibreWolf
        "net.librewolf.librewolf",                    // LibreWolf
        "net.waterfox.waterfox",                      // Waterfox
        "org.waterfoxproject.waterfox",               // Waterfox, earlier builds
        "ai.perplexity.comet",                        // Perplexity Comet
        "com.openai.atlas",                           // ChatGPT Atlas
    ])
    func moreBrowsersAreTreatedAsBrowsers(bundleIdentifier: String) {
        #expect(AccessibilityElementLocator.isBrowser(bundleIdentifier: bundleIdentifier))
    }

}
