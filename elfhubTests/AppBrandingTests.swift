//
//  AppBrandingTests.swift
//  elfhubTests
//
//  The igloo menu bar icon ships in the app's asset catalog as a 22 pt
//  template image, so macOS tints it for light and dark menu bars. The About
//  window says the app's version and build.
//

import AppKit
import Testing
@testable import elfhub

@MainActor
struct AppBrandingTests {

    @Test func theMenuBarIconIsTheIglooTemplateImage() throws {
        let menuBarIcon = try #require(MenuBarPanelManager.makeMenuBarIcon())
        #expect(menuBarIcon.isTemplate)
        #expect(menuBarIcon.size == NSSize(width: 22, height: 22))
    }

    @Test func theAboutWindowSaysTheVersionAndBuild() {
        #expect(AboutView.versionLine(shortVersion: "0.2.0", buildNumber: "57") == "Version 0.2.0 (57)")
        #expect(AboutView.versionLine(shortVersion: "0.2.0", buildNumber: nil) == "Version 0.2.0")
        #expect(AboutView.versionLine(shortVersion: nil, buildNumber: nil) == "")
    }
}
