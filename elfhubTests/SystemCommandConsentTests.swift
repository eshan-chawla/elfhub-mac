//
//  SystemCommandConsentTests.swift
//  elfhubTests
//
//  Key combos and menu items that quit, force quit, lock the screen, log
//  out, switch apps, shut down, restart or sleep ask on their own: a word
//  like "quit" or "close" elsewhere in the request doesn't let them
//  through, and neither does "Dangerously allow everything". Only the
//  user's own words naming that exact action do ("quit Notes").
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct SystemCommandConsentTests {

    private static func context(
        _ action: CompanionScreenAction,
        userUtterance: String,
        applicationName: String? = "Notes"
    ) -> ScreenActionConsentContext {
        var consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.apple.Notes",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: userUtterance
        )
        consentContext.targetApplicationName = applicationName
        return consentContext
    }

    private static func asks(_ action: CompanionScreenAction, userUtterance: String, applicationName: String? = "Notes") -> Bool {
        if case .requiresExplicitConfirmation = ConsentPolicy.evaluate(context(action, userUtterance: userUtterance, applicationName: applicationName)) {
            return true
        }
        return false
    }

    @Test func eachSystemKeyComboIsRecognised() {
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+q")) == .quitApplication)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "command+Q")) == .quitApplication)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+opt+esc")) == .forceQuit)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "option+command+escape")) == .forceQuit)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "ctrl+cmd+q")) == .lockScreen)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "shift+cmd+q")) == .logOut)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+opt+shift+q")) == .logOut)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+tab")) == .switchApplication)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+shift+tab")) == .switchApplication)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+s")) == nil)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "cmd+w")) == nil)
        #expect(ConsentPolicy.systemCommand(of: .key(comboString: "tab")) == nil)
    }

    @Test func menuEquivalentsAndTheAppleMenuAreRecognised() {
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Notes", "Quit Notes"])) == .quitApplication)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Force Quit…"])) == .forceQuit)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Lock Screen"])) == .lockScreen)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Log Out Jamie Appleseed…"])) == .logOut)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Shut Down…"])) == .shutDown)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Restart…"])) == .restart)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Apple", "Sleep"])) == .sleep)
        // Outside the Apple menu, "Restart" is an app's own command (a game, a kernel).
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["Kernel", "Restart"])) == nil)
        #expect(ConsentPolicy.systemCommand(of: .chooseMenuItem(path: ["File", "Save"])) == nil)
    }

    /// Each one asks, even when the request has a quit or close word in it.
    @Test func eachSystemCommandAsksOnItsOwn() {
        let systemSteps: [CompanionScreenAction] = [
            .key(comboString: "cmd+q"),
            .key(comboString: "cmd+opt+esc"),
            .key(comboString: "ctrl+cmd+q"),
            .key(comboString: "cmd+shift+q"),
            .key(comboString: "cmd+tab"),
            .chooseMenuItem(path: ["Notes", "Quit Notes"]),
            .chooseMenuItem(path: ["Apple", "Lock Screen"]),
            .chooseMenuItem(path: ["Apple", "Log Out Jamie Appleseed…"]),
            .chooseMenuItem(path: ["Apple", "Restart…"]),
        ]
        for systemStep in systemSteps {
            #expect(Self.asks(systemStep, userUtterance: "close the dialog and quit fiddling with the font"), "\(systemStep)")
            #expect(Self.asks(systemStep, userUtterance: "make the title bold"), "\(systemStep)")
        }
    }

    @Test func theUsersOwnWordsNamingThatExactActionLetItThrough() {
        // "quit Notes" lets ⌘Q (and Quit Notes) in Notes through…
        #expect(!Self.asks(.key(comboString: "cmd+q"), userUtterance: "quit Notes"))
        #expect(!Self.asks(.chooseMenuItem(path: ["Notes", "Quit Notes"]), userUtterance: "please quit notes"))
        // …but not in another app, and not negated.
        #expect(Self.asks(.key(comboString: "cmd+q"), userUtterance: "quit Notes", applicationName: "Mail"))
        #expect(Self.asks(.key(comboString: "cmd+q"), userUtterance: "don't quit Notes"))
        #expect(Self.asks(.key(comboString: "cmd+q"), userUtterance: "quit", applicationName: nil))
        #expect(!Self.asks(.key(comboString: "ctrl+cmd+q"), userUtterance: "lock my screen"))
        #expect(!Self.asks(.key(comboString: "cmd+opt+esc"), userUtterance: "force quit Photoshop"))
        #expect(!Self.asks(.key(comboString: "cmd+shift+q"), userUtterance: "log out"))
        #expect(Self.asks(.key(comboString: "cmd+shift+q"), userUtterance: "log out of gmail"))
        #expect(!Self.asks(.key(comboString: "cmd+tab"), userUtterance: "switch apps"))
        #expect(!Self.asks(.chooseMenuItem(path: ["Apple", "Restart…"]), userUtterance: "restart my mac"))
        #expect(Self.asks(.chooseMenuItem(path: ["Apple", "Restart…"]), userUtterance: "restart the download"))
    }

    /// "Dangerously allow everything" still asks for these, unless the
    /// user named them; ordinary confirmations it lets through as before.
    @Test func theyAskEvenWhenAllowingEverything() {
        #expect(ScreenActionExecutionMode.allowEverythingWithoutAsking.stepNeedsApproval(
            requiresExplicitConfirmation: true, isRunApproved: true, asksBeforeFirstStep: false,
            stepLeavesApprovedApplications: false, asksInEveryMode: true
        ))
        #expect(!ScreenActionExecutionMode.allowEverythingWithoutAsking.stepNeedsApproval(
            requiresExplicitConfirmation: true, isRunApproved: true, asksBeforeFirstStep: false,
            stepLeavesApprovedApplications: false, asksInEveryMode: false
        ))
        #expect(ScreenActionExecutionMode.autoFire.stepNeedsApproval(
            requiresExplicitConfirmation: true, isRunApproved: true, asksBeforeFirstStep: false,
            stepLeavesApprovedApplications: false, asksInEveryMode: true
        ))

        func resolved(_ action: CompanionScreenAction, userUtterance: String) -> ResolvedScreenAction {
            let consentContext = Self.context(action, userUtterance: userUtterance)
            return ResolvedScreenAction(
                action: action,
                coreGraphicsTargetPoint: nil,
                appKitTargetPoint: nil,
                displayFrame: nil,
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.Notes",
                consentDecision: ConsentPolicy.evaluate(consentContext),
                consequentialEffect: ConsentPolicy.consequentialEffect(of: consentContext)
            )
        }
        #expect(resolved(.key(comboString: "cmd+tab"), userUtterance: "rename the note").asksInEveryMode)
        #expect(!resolved(.key(comboString: "cmd+tab"), userUtterance: "switch apps").asksInEveryMode)
        #expect(!resolved(.key(comboString: "cmd+delete"), userUtterance: "rename the note").asksInEveryMode)
    }

    /// A spoken yes names the action: "yes, lock it", not a bare "yes".
    @Test func aSpokenYesMustNameTheSystemCommand() {
        let consentContext = Self.context(.key(comboString: "ctrl+cmd+q"), userUtterance: "rename the note")
        let resolvedAction = ResolvedScreenAction(
            action: .key(comboString: "ctrl+cmd+q"),
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.apple.Notes",
            consentDecision: ConsentPolicy.evaluate(consentContext),
            consequentialEffect: ConsentPolicy.consequentialEffect(of: consentContext)
        )
        let pendingConsent = PendingScreenActionConsent(
            resolvedActions: [resolvedAction],
            summary: "press ctrl+cmd+q",
            includesHighRiskAction: true,
            screenCaptures: [],
            userUtterance: "rename the note"
        )
        #expect(pendingConsent.requiredConfirmationVerbKeywords.contains("lock"))
        #expect(SpokenConfirmationParser.interpret("yes", requiredVerbKeywords: pendingConsent.requiredConfirmationVerbKeywords) == .needsVerbRestatement)
        #expect(SpokenConfirmationParser.interpret("yes lock it", requiredVerbKeywords: pendingConsent.requiredConfirmationVerbKeywords) == .confirmed)
    }
}
