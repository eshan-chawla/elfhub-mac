//
//  SystemCommandTargetTests.swift
//  elfhubTests
//
//  The A1 review's fixes to the system-command ask: a click or a pressed
//  control on a menu item, a Dock menu item or a loginwindow button that
//  quits, force quits, locks, logs out, shuts down, restarts or sleeps asks
//  in every mode, like the key combo and the menu path do; menu items are
//  known by their shortcut whatever the language; the user's words have to
//  name the action itself ("log out of gmail", "reboot the router" and
//  "lock screen settings" don't); a spoken yes names the action's own verb;
//  Spotlight and Alfred ask before Return runs what was typed.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct SystemCommandTargetTests {

    private static let point = CGPoint(x: 10, y: 10)
    private static let click = CompanionScreenAction.click(screenshotPixel: point, label: nil, screenNumber: nil)

    private static func menuItem(
        _ title: String,
        in bundleIdentifier: String = "com.apple.Notes",
        shortcut: String? = nil,
        isInTheAppleMenu: Bool = false,
        menuBarMenuTitle: String? = nil
    ) -> AccessibilityElementFacts {
        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 120, height: 20),
            role: "AXMenuItem",
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier
        )
        facts.menuItemShortcut = shortcut
        facts.isInTheAppleMenu = isInTheAppleMenu
        facts.menuBarMenuTitle = menuBarMenuTitle
        return facts
    }

    private static func button(_ title: String, in bundleIdentifier: String) -> AccessibilityElementFacts {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 80, height: 20),
            role: "AXButton",
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier
        )
    }

    private static func resolved(
        _ action: CompanionScreenAction,
        target: AccessibilityElementFacts? = nil,
        chosenMenuItem: AccessibilityElementFacts? = nil,
        frontmost: String = "com.apple.Notes",
        userUtterance: String = "tidy my notes",
        applicationName: String? = "Notes"
    ) -> ResolvedScreenAction {
        var consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: target,
            frontmostApplicationBundleIdentifier: frontmost,
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: userUtterance
        )
        consentContext.targetApplicationName = applicationName
        consentContext.chosenMenuItemFacts = chosenMenuItem
        consentContext.runningApplicationNames = ["Notes", "Safari"]
        var resolvedAction = ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: target,
            frontmostApplicationBundleIdentifier: frontmost,
            consentDecision: ConsentPolicy.evaluate(consentContext),
            consequentialEffect: ConsentPolicy.consequentialEffect(of: consentContext)
        )
        resolvedAction.chosenMenuItemFacts = chosenMenuItem
        return resolvedAction
    }

    /// With "allow everything" on, a step asks only when it asks in every mode.
    private static func asksWithEverythingAllowed(_ resolvedAction: ResolvedScreenAction) -> Bool {
        ScreenActionExecutionMode.allowEverythingWithoutAsking.stepNeedsApproval(
            requiresExplicitConfirmation: resolvedAction.requiresExplicitConfirmation,
            isRunApproved: true,
            asksBeforeFirstStep: false,
            stepLeavesApprovedApplications: false,
            asksInEveryMode: resolvedAction.asksInEveryMode
        )
    }

    // MARK: - Ruling 1: pointer and element steps

    @Test func clickingAMenuItemThatLeavesTheSessionAsksWithEverythingAllowed() {
        let leavingTargets: [(AccessibilityElementFacts, SystemCommand)] = [
            (Self.menuItem("Shut Down…", in: "com.apple.finder", isInTheAppleMenu: true), .shutDown),
            (Self.menuItem("Log Out Jamie Appleseed…", in: "com.apple.finder", isInTheAppleMenu: true), .logOut),
            (Self.menuItem("Quit Notes", menuBarMenuTitle: "Notes"), .quitApplication),
            (Self.menuItem("Force Quit…", in: "com.apple.finder", isInTheAppleMenu: true), .forceQuit),
            (Self.menuItem("Lock Screen", in: "com.apple.finder", isInTheAppleMenu: true), .lockScreen),
            // The Dock's own menu after a right-click on an app's icon.
            (Self.menuItem("Quit", in: "com.apple.dock"), .quitApplication),
            (Self.button("Shut Down", in: "com.apple.loginwindow"), .shutDown),
            (Self.button("Force Quit", in: "com.apple.loginwindow"), .forceQuit),
        ]
        let pointerAndElementSteps: [CompanionScreenAction] = [
            Self.click,
            .doubleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
            .tripleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
            .pressElement(identifier: "c1", title: nil),
            .withModifierKeys(["shift"], Self.click),
        ]
        for (target, expectedCommand) in leavingTargets {
            for step in pointerAndElementSteps {
                let resolvedAction = Self.resolved(step, target: target)
                #expect(resolvedAction.systemCommand == expectedCommand, "\(target.title ?? "") \(step)")
                #expect(resolvedAction.asksInEveryMode, "\(target.title ?? "") \(step)")
                #expect(Self.asksWithEverythingAllowed(resolvedAction), "\(target.title ?? "") \(step)")
            }
        }
        // An ordinary menu item or button doesn't.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Zoom In", menuBarMenuTitle: "View")).systemCommand == nil)
        #expect(Self.resolved(Self.click, target: Self.button("Cancel", in: "com.apple.loginwindow")).systemCommand == nil)
        // "Restart" outside the Apple menu is an app's own command.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Restart", menuBarMenuTitle: "Kernel")).systemCommand == nil)
        // A button titled "Quit" in an app's own window is judged as before (closeOrQuit, asks unless allowed).
        #expect(Self.resolved(Self.click, target: Self.button("Quit", in: "com.apple.Notes")).systemCommand == nil)
    }

    @Test func lockScreenIsACloseOrQuitTitle() {
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "Lock Screen") == .closeOrQuit)
    }

    // MARK: - Ruling 4: localized menus

    @Test func menuItemsAreKnownByTheirShortcutWhateverTheLanguage() {
        let germanTargets: [(AccessibilityElementFacts, SystemCommand)] = [
            (Self.menuItem("Notizen beenden", shortcut: "cmd+q", menuBarMenuTitle: "Notizen"), .quitApplication),
            (Self.menuItem("Sofort beenden …", in: "com.apple.finder", shortcut: "cmd+opt+esc", isInTheAppleMenu: true), .forceQuit),
            (Self.menuItem("Bildschirm sperren", in: "com.apple.finder", shortcut: "ctrl+cmd+q", isInTheAppleMenu: true), .lockScreen),
            (Self.menuItem("„Jamie Appleseed“ abmelden …", in: "com.apple.finder", shortcut: "cmd+shift+q", isInTheAppleMenu: true), .logOut),
            (Self.menuItem("„Jamie Appleseed“ sofort abmelden", in: "com.apple.finder", shortcut: "cmd+opt+shift+q", isInTheAppleMenu: true), .logOut),
            // No shortcut: the Apple menu's Shut Down, Restart and Sleep, by their German titles.
            (Self.menuItem("Ausschalten …", in: "com.apple.finder", isInTheAppleMenu: true), .shutDown),
            (Self.menuItem("Neustart …", in: "com.apple.finder", isInTheAppleMenu: true), .restart),
            (Self.menuItem("Ruhezustand", in: "com.apple.finder", isInTheAppleMenu: true), .sleep),
            (Self.menuItem("Beenden", in: "com.apple.dock"), .quitApplication),
            (Self.menuItem("Sofort beenden", in: "com.apple.dock"), .forceQuit),
        ]
        for (target, expectedCommand) in germanTargets {
            let resolvedAction = Self.resolved(Self.click, target: target, applicationName: "Notizen")
            #expect(resolvedAction.systemCommand == expectedCommand, "\(target.title ?? "")")
            #expect(Self.asksWithEverythingAllowed(resolvedAction), "\(target.title ?? "")")
        }
        // The menu path: the item found in the app's menu bar carries its shortcut.
        let chosenQuit = Self.resolved(
            .chooseMenuItem(path: ["Notizen", "Notizen beenden"]),
            chosenMenuItem: Self.menuItem("Notizen beenden", shortcut: "cmd+q", menuBarMenuTitle: "Notizen"),
            applicationName: "Notizen"
        )
        #expect(chosenQuit.systemCommand == .quitApplication)
        #expect(Self.asksWithEverythingAllowed(chosenQuit))
        // The first menu is the Apple menu, whatever it's called.
        let chosenShutDown = Self.resolved(
            .chooseMenuItem(path: ["", "Ausschalten …"]),
            chosenMenuItem: Self.menuItem("Ausschalten …", in: "com.apple.finder", isInTheAppleMenu: true)
        )
        #expect(chosenShutDown.systemCommand == .shutDown)
        // ⌘S is no system command in any language.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Sichern", shortcut: "cmd+s")).systemCommand == nil)
    }

    /// Items without a shortcut (the Apple menu's Shut Down, Restart and
    /// Sleep, the Dock's Quit and Force Quit, loginwindow's buttons) are known
    /// by their Spanish and Hindi titles too.
    @Test func spanishAndHindiTitlesWithoutAShortcutAreKnown() {
        let localizedTargets: [(AccessibilityElementFacts, SystemCommand)] = [
            // Spanish
            (Self.menuItem("Apagar equipo…", in: "com.apple.finder", isInTheAppleMenu: true), .shutDown),
            (Self.menuItem("Apagar…", in: "com.apple.finder", isInTheAppleMenu: true), .shutDown),
            (Self.menuItem("Reiniciar…", in: "com.apple.finder", isInTheAppleMenu: true), .restart),
            (Self.menuItem("Reposo", in: "com.apple.finder", isInTheAppleMenu: true), .sleep),
            (Self.menuItem("Bloquear pantalla", in: "com.apple.finder", isInTheAppleMenu: true), .lockScreen),
            (Self.menuItem("Cerrar sesión de Jamie Appleseed…", in: "com.apple.finder", isInTheAppleMenu: true), .logOut),
            (Self.menuItem("Salir", in: "com.apple.dock"), .quitApplication),
            (Self.menuItem("Forzar salida", in: "com.apple.dock"), .forceQuit),
            (Self.button("Apagar", in: "com.apple.loginwindow"), .shutDown),
            (Self.button("Volver a abrir", in: "com.apple.loginwindow"), .forceQuit),
            // Hindi
            (Self.menuItem("शट डाउन करें…", in: "com.apple.finder", isInTheAppleMenu: true), .shutDown),
            (Self.menuItem("रीस्टार्ट करें…", in: "com.apple.finder", isInTheAppleMenu: true), .restart),
            (Self.menuItem("स्लीप", in: "com.apple.finder", isInTheAppleMenu: true), .sleep),
            (Self.menuItem("स्क्रीन लॉक करें", in: "com.apple.finder", isInTheAppleMenu: true), .lockScreen),
            (Self.menuItem("Jamie Appleseed को लॉग आउट करें…", in: "com.apple.finder", isInTheAppleMenu: true), .logOut),
            (Self.menuItem("बाहर निकलें", in: "com.apple.dock"), .quitApplication),
            (Self.menuItem("बलपूर्वक बाहर निकलें", in: "com.apple.dock"), .forceQuit),
        ]
        for (target, expectedCommand) in localizedTargets {
            let resolvedAction = Self.resolved(Self.click, target: target, applicationName: "Notas")
            #expect(resolvedAction.systemCommand == expectedCommand, "\(target.title ?? "")")
            #expect(Self.asksWithEverythingAllowed(resolvedAction), "\(target.title ?? "")")
        }
        // Shut Down, Restart and Sleep outside the Apple menu are an app's own commands, as in English.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Reiniciar", menuBarMenuTitle: "Kernel")).systemCommand == nil)
        #expect(Self.resolved(Self.click, target: Self.menuItem("रीस्टार्ट करें", menuBarMenuTitle: "Kernel")).systemCommand == nil)
        // Ordinary items aren't system commands.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Salida de audio", menuBarMenuTitle: "Ver")).systemCommand == nil)
        #expect(Self.resolved(Self.click, target: Self.menuItem("Guardar", menuBarMenuTitle: "Archivo")).systemCommand == nil)
        #expect(Self.resolved(Self.click, target: Self.menuItem("सेव करें", menuBarMenuTitle: "फ़ाइल")).systemCommand == nil)
        #expect(Self.resolved(Self.click, target: Self.button("Cancelar", in: "com.apple.loginwindow")).systemCommand == nil)
    }

    /// A title only says what an item does when it has no shortcut: an item
    /// whose shortcut is no system command is no system command, whatever
    /// its title ends with ("Vollbildmodus beenden" is ⌃⌘F, leaving full screen).
    @Test func aMenuItemWithAnOrdinaryShortcutIsNotJudgedByItsTitle() {
        let leaveFullScreen = Self.menuItem("Vollbildmodus beenden", shortcut: "ctrl+cmd+f", menuBarMenuTitle: "Darstellung")
        let clicked = Self.resolved(Self.click, target: leaveFullScreen, applicationName: "Notizen")
        #expect(clicked.systemCommand == nil)
        #expect(!Self.asksWithEverythingAllowed(clicked))
        let chosen = Self.resolved(
            .chooseMenuItem(path: ["Darstellung", "Vollbildmodus beenden"]),
            chosenMenuItem: leaveFullScreen,
            applicationName: "Notizen"
        )
        #expect(chosen.systemCommand == nil)
        #expect(!Self.asksWithEverythingAllowed(chosen))
        // Without a shortcut, the title still tells.
        #expect(Self.resolved(Self.click, target: Self.menuItem("Beenden", in: "com.apple.dock")).systemCommand == .quitApplication)
    }

    /// The Dock's Quit quits the app whose icon the menu belongs to: "quit
    /// Notes" names it, though the menu is the Dock's.
    @Test func theDocksQuitIsNamedByTheAppItBelongsTo() {
        var docksQuit = Self.menuItem("Quit", in: "com.apple.dock")
        docksQuit.dockItemTitle = "Notes"
        let quitNotes = Self.resolved(Self.click, target: docksQuit, frontmost: "com.apple.Safari", userUtterance: "quit Notes", applicationName: "Dock")
        #expect(quitNotes.systemCommand == .quitApplication)
        #expect(!quitNotes.requiresExplicitConfirmation)
        let quitSafari = Self.resolved(Self.click, target: docksQuit, frontmost: "com.apple.Safari", userUtterance: "quit Safari", applicationName: "Dock")
        #expect(quitSafari.requiresExplicitConfirmation)
    }

    @Test func aMenuItemsShortcutIsReadFromItsAccessibilityAttributes() {
        // AXMenuItemCmdModifiers: 0 is ⌘ alone; shift 1, option 2, control 4, no ⌘ 8.
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "Q", modifiers: 0, glyph: nil) == "cmd+q")
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "Q", modifiers: 4, glyph: nil) == "cmd+ctrl+q")
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "Q", modifiers: 1, glyph: nil) == "cmd+shift+q")
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "Q", modifiers: 3, glyph: nil) == "cmd+opt+shift+q")
        // ⎋ comes as a glyph (27) or as the escape character.
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: nil, modifiers: 2, glyph: 27) == "cmd+opt+esc")
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "\u{1b}", modifiers: 2, glyph: nil) == "cmd+opt+esc")
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: nil, modifiers: nil, glyph: nil) == nil)
        #expect(MenuItemShortcut.canonicalCombo(commandCharacter: "Q", modifiers: 8, glyph: nil) == "q")
    }

    // MARK: - Ruling 2: the user's words name the action itself

    private static func asks(_ action: CompanionScreenAction, userUtterance: String, applicationName: String? = "Notes") -> Bool {
        Self.resolved(action, userUtterance: userUtterance, applicationName: applicationName).requiresExplicitConfirmation
    }

    @Test func wordsAboutSomethingElseDontNameTheAction() {
        let logOut = CompanionScreenAction.key(comboString: "cmd+shift+q")
        #expect(Self.asks(logOut, userUtterance: "log me out of gmail"))
        #expect(Self.asks(logOut, userUtterance: "log off of slack"))
        #expect(Self.asks(logOut, userUtterance: "sign out of my bank and log out"))
        #expect(!Self.asks(logOut, userUtterance: "log out of my mac"))
        #expect(!Self.asks(logOut, userUtterance: "log me out"))

        let restart = CompanionScreenAction.chooseMenuItem(path: ["Apple", "Restart…"])
        #expect(Self.asks(restart, userUtterance: "reboot the router"))
        #expect(Self.asks(restart, userUtterance: "reboot"))
        #expect(!Self.asks(restart, userUtterance: "reboot my mac"))
        #expect(!Self.asks(restart, userUtterance: "restart the computer"))

        let lock = CompanionScreenAction.key(comboString: "ctrl+cmd+q")
        #expect(Self.asks(lock, userUtterance: "open lock screen settings"))
        #expect(Self.asks(lock, userUtterance: "change my lock screen wallpaper"))
        #expect(Self.asks(lock, userUtterance: "set a lock screen message"))
        #expect(!Self.asks(lock, userUtterance: "lock my screen"))
        #expect(!Self.asks(lock, userUtterance: "lock the screen please"))

        let switchApps = CompanionScreenAction.key(comboString: "cmd+tab")
        #expect(Self.asks(switchApps, userUtterance: "switch app icons to dark"))
        #expect(!Self.asks(switchApps, userUtterance: "switch apps"))
        #expect(!Self.asks(switchApps, userUtterance: "switch to Safari"))
        #expect(Self.asks(switchApps, userUtterance: "switch to dark mode"))
    }

    /// "Quit" alone on a menu item names no app: "quit" in the request isn't "quit Notes".
    @Test func aBareQuitTitleAddsNoPhrase() {
        #expect(Self.asks(.chooseMenuItem(path: ["Notes", "Quit"]), userUtterance: "quit fiddling with the font"))
        #expect(Self.asks(.chooseMenuItem(path: ["Notes", "Quit"]), userUtterance: "quit"))
        #expect(!Self.asks(.chooseMenuItem(path: ["Notes", "Quit"]), userUtterance: "quit notes"))
        #expect(!Self.asks(.chooseMenuItem(path: ["Notes", "Quit and Keep Windows"]), userUtterance: "quit and keep windows"))
    }

    // MARK: - Ruling 3: a spoken yes names the action's own verb

    private static func pending(_ resolvedActions: [ResolvedScreenAction]) -> PendingScreenActionConsent {
        PendingScreenActionConsent(
            resolvedActions: resolvedActions,
            summary: "a step",
            includesHighRiskAction: true,
            screenCaptures: [],
            userUtterance: "tidy my notes"
        )
    }

    @Test func aSpokenYesUsesOnlyTheActionsOwnVerb() {
        let cases: [(CompanionScreenAction, String, String)] = [
            (.key(comboString: "ctrl+cmd+q"), "yes lock", "yes, lock"),
            (.key(comboString: "cmd+shift+q"), "yes log out", "yes, log out"),
            (.key(comboString: "cmd+tab"), "yes switch", "yes, switch"),
            (.key(comboString: "cmd+q"), "yes quit", "yes, quit"),
            (.chooseMenuItem(path: ["Apple", "Shut Down…"]), "yes shut down", "yes, shut down"),
        ]
        for (action, spokenYes, expectedPhrase) in cases {
            let pendingConsent = Self.pending([Self.resolved(action)])
            #expect(pendingConsent.spokenYesPhrase == expectedPhrase, "\(action)")
            let keywords = pendingConsent.requiredConfirmationVerbKeywords
            #expect(SpokenConfirmationParser.interpret(spokenYes, requiredVerbKeywords: keywords) == .confirmed, "\(action)")
            #expect(SpokenConfirmationParser.interpret("yes", requiredVerbKeywords: keywords) == .needsVerbRestatement, "\(action)")
        }
        // ⌘Q's effect words ("close", "exit", "sleep") don't answer it: only "quit".
        let quitKeywords = Self.pending([Self.resolved(.key(comboString: "cmd+q"))]).requiredConfirmationVerbKeywords
        #expect(SpokenConfirmationParser.interpret("yes close it", requiredVerbKeywords: quitKeywords) == .needsVerbRestatement)
        #expect(SpokenConfirmationParser.interpret("yes restart", requiredVerbKeywords: quitKeywords) == .needsVerbRestatement)
        // An ordinary consequential step still says its effect.
        let sendKeywords = Self.pending([Self.resolved(Self.click, target: Self.button("Send", in: "com.apple.mail"))])
        #expect(sendKeywords.spokenYesPhrase == "yes, send it")
    }

    // MARK: - Ruling 9: Spotlight and Alfred

    @Test func returnInSpotlightOrAlfredAsksInEveryMode() {
        for launcher in ["com.apple.Spotlight", "com.runningwithcrayons.Alfred"] {
            let pressReturn = Self.resolved(.key(comboString: "return"), frontmost: launcher, userUtterance: "log out", applicationName: "Spotlight")
            #expect(pressReturn.asksInEveryMode, "\(launcher)")
            #expect(Self.asksWithEverythingAllowed(pressReturn), "\(launcher)")
            let typeAndReturn = Self.resolved(.type(text: "Log Out\n"), frontmost: launcher, userUtterance: "log out", applicationName: "Spotlight")
            #expect(typeAndReturn.asksInEveryMode, "\(launcher)")
            // Typing without Return runs nothing.
            #expect(!Self.resolved(.type(text: "Notes"), frontmost: launcher).asksInEveryMode, "\(launcher)")
        }
        #expect(!Self.resolved(.key(comboString: "return"), frontmost: "com.apple.Notes").asksInEveryMode)
    }

    /// Any Return combo, and any click or pressed control on a launcher's
    /// own element, runs what's in it: asked on the card in every mode, in
    /// Spotlight, Alfred, Raycast and LaunchBar.
    @Test func everyWayOfRunningSomethingInALauncherAsksInEveryMode() {
        let launchers = ["com.apple.Spotlight", "com.runningwithcrayons.Alfred", "com.raycast.macos", "at.obdev.LaunchBar"]
        for launcher in launchers {
            for combo in ["return", "cmd+return", "opt+return", "ctrl+return", "shift+return", "cmd+shift+enter", "keypad_enter"] {
                let pressReturn = Self.resolved(.key(comboString: combo), frontmost: launcher, userUtterance: "log out", applicationName: "Launcher")
                #expect(pressReturn.asksInEveryMode, "\(launcher) \(combo)")
                #expect(Self.asksWithEverythingAllowed(pressReturn), "\(launcher) \(combo)")
            }
            let result = Self.button("Log Out", in: launcher)
            let pointerAndElementSteps: [CompanionScreenAction] = [
                Self.click,
                .doubleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
                .tripleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
                .rightClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
                .pressElement(identifier: "c1", title: "Log Out"),
                .withModifierKeys(["cmd"], Self.click),
            ]
            for step in pointerAndElementSteps {
                // The launcher's element, even with another app in front.
                let clickInTheLauncher = Self.resolved(step, target: result, frontmost: "com.apple.Notes", userUtterance: "log out", applicationName: "Launcher")
                #expect(clickInTheLauncher.asksInEveryMode, "\(launcher) \(step)")
                #expect(Self.asksWithEverythingAllowed(clickInTheLauncher), "\(launcher) \(step)")
            }
            // Typing alone runs nothing.
            #expect(!Self.resolved(.type(text: "Notes"), frontmost: launcher).asksInEveryMode, "\(launcher)")
        }
        // A click on another app's element while a launcher is in front isn't the launcher's.
        #expect(!Self.resolved(Self.click, target: Self.button("Bold", in: "com.apple.Notes"), frontmost: "com.raycast.macos").asksInEveryMode)
        #expect(!Self.resolved(.key(comboString: "cmd+return"), frontmost: "com.apple.Notes").asksInEveryMode)
    }
}
