//
//  ConsentPolicy.swift
//  elfhub
//
//  Decides how much consent one screen action needs. Pure and unit-tested so
//  the rules are easy to audit.
//
//  Principles:
//   - The model never decides consent. Risk comes from the REAL target the
//     Accessibility API reports (its title, whether it's a password field or
//     a dialog's default button), the frontmost app and the web page it sits
//     on. The model's own label may only make an action MORE cautious, never
//     less, because text on screen can manipulate what the model writes.
//   - Authorization comes from the user's literal words and is scoped:
//     "fill in the form" does not authorize submitting it; "send it"
//     authorizes the send; "don't send it" authorizes nothing.
//   - Secrets and privacy-blocked apps are always the user's own step.
//   - Approval is bound to what was shown: if a re-check right before an
//     action fires finds it riskier than when the user (or auto-fire)
//     approved it, it needs a fresh approval.
//

import CoreGraphics
import Foundation

/// Consequential effects that need the user's explicit say-so.
enum ConsentSensitiveEffect: String, CaseIterable {
    case send
    case delete
    case purchase
    case submit
    case closeOrQuit

    /// Plain-English verb used when asking for confirmation.
    var spokenVerb: String {
        switch self {
        case .send: return "send"
        case .delete: return "delete"
        case .purchase: return "buy"
        case .submit: return "submit"
        case .closeOrQuit: return "close"
        }
    }

    /// The approval panel's warning, a whole sentence in the app's language (the verb isn't put into a translated
    /// frame, so it agrees with its sentence).
    var approvalPanelWarning: String {
        switch self {
        case .send:
            return String(localized: "This would send something. Check it before you go ahead.", comment: "Screen action approval panel: warning before a send.")
        case .delete:
            return String(localized: "This would delete something. Check it before you go ahead.", comment: "Screen action approval panel: warning before a delete.")
        case .purchase:
            return String(localized: "This would buy something. Check it before you go ahead.", comment: "Screen action approval panel: warning before a purchase.")
        case .submit:
            return String(localized: "This would submit something. Check it before you go ahead.", comment: "Screen action approval panel: warning before submitting a form.")
        case .closeOrQuit:
            return String(localized: "This would close something. Check it before you go ahead.", comment: "Screen action approval panel: warning before closing a window or quitting an app.")
        }
    }
}

enum ScreenActionConsentDecision: Equatable {
    /// Ordinary action the user asked for: show the target, then do it.
    case proceedWithPreview
    /// Consequential: wait for an explicit "go" / Confirm, even in auto-fire mode.
    case requiresExplicitConfirmation(reason: String)
    /// elfhub must not do this at all; hand it back to the user.
    case usersStep(reason: String)
}

struct ScreenActionConsentContext {
    var action: CompanionScreenAction
    /// The real element the action lands on: the element under the target
    /// point for click/scroll, the focused element for type/key, when known.
    let targetElementFacts: AccessibilityElementFacts?
    let frontmostApplicationBundleIdentifier: String?
    /// True when the target or frontmost app is on the privacy blocklist.
    let isTargetApplicationPrivacyBlocked: Bool
    /// What the user actually said or typed this turn.
    let userUtterance: String
    /// True while macOS Secure Event Input is on — some password field (or
    /// Terminal's "Secure Keyboard Entry") currently owns the keyboard.
    var isSecureEventInputActive: Bool = false
    /// For a drag: the element it would drop onto (the Trash makes a drag a
    /// delete), when known.
    var dragDropTargetElementFacts: AccessibilityElementFacts? = nil
    /// True when the target is on a private website (PrivateWebsiteList).
    var isTargetWebsitePrivate: Bool = false
    /// The name of the app the step goes to ("Notes"), so "quit Notes" in
    /// the user's words can let ⌘Q in Notes through; nil when unknown.
    var targetApplicationName: String? = nil
    /// What the user said to the screen agent while it worked, in order
    /// (ScreenAgentSteering). Read after `userUtterance`: a later message
    /// can withdraw what an earlier one allowed ("don't send it") or name
    /// something the way the user's own words always can. Nothing in them
    /// answers or removes a card ("just do it" names nothing).
    var steeringWords: [String] = []
    /// A menu path step: the item found at that path in the app's menu bar,
    /// with its shortcut and whether it's in the Apple menu; nil when it
    /// wasn't read.
    var chosenMenuItemFacts: AccessibilityElementFacts? = nil
    /// The names of the apps open now, for ⌘Tab: "switch to Safari" names
    /// a switch only when Safari is one of them ("switch to dark mode" doesn't).
    var runningApplicationNames: [String] = []
}

/// A menu item's shortcut from its Accessibility attributes.
nonisolated enum MenuItemShortcut {
    /// AXMenuItemCmdModifiers bits: shift, option, control, and "no ⌘".
    static let shiftBit = 1 << 0
    static let optionBit = 1 << 1
    static let controlBit = 1 << 2
    static let noCommandBit = 1 << 3
    /// AXMenuItemCmdGlyph for ⎋ (kMenuEscapeGlyph).
    static let escapeGlyph = 27

    /// The shortcut as `ConsentPolicy.canonicalKeyCombo` writes it
    /// ("cmd+opt+esc"), or nil when the item has none.
    static func canonicalCombo(commandCharacter: String?, modifiers: Int?, glyph: Int?) -> String? {
        let keyName: String
        if let commandCharacter, !commandCharacter.isEmpty {
            keyName = commandCharacter == "\u{1b}" ? "esc" : commandCharacter.lowercased()
        } else if glyph == escapeGlyph {
            keyName = "esc"
        } else {
            return nil
        }
        let modifierBits = modifiers ?? 0
        var parts: [String] = []
        if modifierBits & noCommandBit == 0 { parts.append("cmd") }
        if modifierBits & controlBit != 0 { parts.append("ctrl") }
        if modifierBits & optionBit != 0 { parts.append("opt") }
        if modifierBits & shiftBit != 0 { parts.append("shift") }
        parts.append(keyName)
        return parts.joined(separator: "+")
    }
}

/// Commands that leave the app or the session: quitting, force quitting,
/// locking the screen, logging out, switching apps, and the Apple menu's
/// Shut Down, Restart and Sleep. Each asks on its own (in every mode),
/// whatever else the user asked for, unless their own words named that
/// exact action.
enum SystemCommand: String, CaseIterable {
    case quitApplication
    case forceQuit
    case lockScreen
    case logOut
    case switchApplication
    case shutDown
    case restart
    case sleep

    /// Why the card asks, in the consent card's words.
    var confirmationReason: String {
        switch self {
        case .quitApplication: return "this would quit an app"
        case .forceQuit: return "this would force quit an app"
        case .lockScreen: return "this would lock the screen"
        case .logOut: return "this would log you out"
        case .switchApplication: return "this would switch to another app"
        case .shutDown: return "this would shut down the Mac"
        case .restart: return "this would restart the Mac"
        case .sleep: return "this would put the Mac to sleep"
        }
    }

    /// Words a spoken yes must name ("yes, lock it").
    var confirmationVerbKeywords: [String] {
        switch self {
        case .quitApplication: return ["quit"]
        case .forceQuit: return ["force quit", "quit"]
        case .lockScreen: return ["lock"]
        case .logOut: return ["log out", "sign out"]
        case .switchApplication: return ["switch"]
        case .shutDown: return ["shut down"]
        case .restart: return ["restart"]
        case .sleep: return ["sleep"]
        }
    }
}

enum ConsentPolicy {

    /// Words that, on a button/menu title, mean the action has that effect.
    static let targetTitleKeywordsByEffect: [ConsentSensitiveEffect: [String]] = [
        .send: ["send", "post", "publish", "reply", "tweet", "share", "message"],
        // "Don't Save" throws a document's changes away (macOS writes it
        // with a curly apostrophe); "move to trash" and "delete draft" are
        // named for clarity, though "trash" and "delete" already match them.
        .delete: ["delete", "remove", "trash", "erase", "discard", "clear all", "empty trash", "uninstall", "revert", "revert to",
                  "don't save", "don’t save", "dont save", "do not save", "delete draft", "move to trash"],
        .purchase: ["buy", "purchase", "pay", "checkout", "check out", "place order", "subscribe", "order now"],
        .submit: ["submit", "confirm", "sign up", "register", "apply", "accept", "agree"],
        .closeOrQuit: ["quit", "close", "log out", "sign out", "shut down", "restart", "sleep", "force quit", "lock screen"]
    ]

    /// The same words in Spanish, Hindi and German, for apps and pages in
    /// those languages. Read only when no English word matched, so they add
    /// cards and never change the effect an English title has. Matched as
    /// whole words after folding case and accents (`WebCommitmentConsent.folded`).
    /// Words every ordinary dialog uses are left out: Spanish "Aceptar" is
    /// the OK button, Hindi "छोड़ें" is Skip, and "करें" alone just means "do".
    static let targetTitleKeywordsInOtherLanguagesByEffect: [ConsentSensitiveEffect: [String]] = [
        .send: [
            "enviar", "publicar", "responder", "responder a todos", "reenviar", "compartir",
            "भेजें", "भेजो", "पोस्ट करें", "प्रकाशित करें", "जवाब दें", "उत्तर दें", "शेयर करें", "साझा करें",
            "senden", "absenden", "veröffentlichen", "posten", "antworten", "teilen",
        ],
        .delete: [
            "eliminar", "borrar", "suprimir", "quitar", "descartar", "vaciar papelera", "vaciar la papelera",
            "trasladar a la papelera", "mover a la papelera", "desinstalar", "no guardar",
            "डिलीट", "हटाएँ", "हटाएं", "हटाओ", "मिटाएँ", "मिटाएं", "मिटाओ", "ट्रैश में ले जाएँ", "ट्रैश में डालें",
            "ट्रैश खाली करें", "अनइंस्टॉल करें", "सेव न करें", "सहेजें नहीं",
            "löschen", "entfernen", "in den papierkorb", "papierkorb entleeren", "deinstallieren", "verwerfen", "nicht sichern",
            "nicht speichern",
        ],
        .purchase: [
            "comprar", "pagar", "finalizar compra", "tramitar pedido", "realizar pedido", "hacer pedido", "pedir ahora",
            "suscribirse", "suscribirme", "transferir dinero",
            "खरीदें", "ख़रीदें", "खरीदो", "भुगतान करें", "पेमेंट करें", "ऑर्डर करें", "ऑर्डर दें", "चेकआउट", "सदस्यता लें",
            "सब्सक्राइब करें", "पैसे ट्रांसफर करें",
            "kaufen", "bezahlen", "zur kasse", "bestellen", "abonnieren", "überweisen",
        ],
        .submit: [
            "confirmar", "registrarse", "registrarme", "aplicar", "acepto",
            "सबमिट करें", "जमा करें", "पुष्टि करें", "साइन अप करें", "रजिस्टर करें", "पंजीकरण करें", "स्वीकार करें", "सहमत हूँ",
            "सहमत हूं", "लागू करें",
            "bestätigen", "registrieren", "akzeptieren", "zustimmen", "einreichen", "anwenden",
        ],
        .closeOrQuit: [
            "salir", "cerrar", "cerrar sesión", "apagar", "reiniciar", "reposo", "forzar salida", "bloquear pantalla",
            "बंद करें", "बाहर निकलें", "लॉग आउट", "साइन आउट", "शट डाउन", "रीस्टार्ट करें", "पुनः आरंभ करें", "पुनरारंभ करें",
            "स्लीप", "बलपूर्वक", "स्क्रीन लॉक करें",
            "beenden", "schließen", "abmelden", "ausschalten", "neustart", "neu starten", "ruhezustand", "bildschirm sperren",
        ],
    ]

    /// Titles whose words are quitting words in those languages but that
    /// leave only full screen. Taken out of a title before its other-language
    /// words are matched.
    static let otherLanguageTitlePhrasesThatLeaveOnlyFullScreen = [
        "salir de pantalla completa", "vollbildmodus beenden", "पूर्ण स्क्रीन से बाहर निकलें", "फ़ुल स्क्रीन से बाहर निकलें",
        "फुल स्क्रीन से बाहर निकलें",
    ]

    /// Words in the user's request that authorize that effect.
    static let utteranceKeywordsByEffect: [ConsentSensitiveEffect: [String]] = [
        .send: ["send", "post", "publish", "reply", "tweet", "share", "message"],
        .delete: ["delete", "remove", "trash", "erase", "discard", "clear", "empty", "uninstall", "get rid of", "revert"],
        .purchase: ["buy", "purchase", "pay", "checkout", "check out", "order", "subscribe"],
        .submit: ["submit", "confirm", "sign up", "register", "apply", "accept", "agree", "finish", "complete"],
        .closeOrQuit: ["quit", "close", "log out", "sign out", "exit", "shut down", "restart", "sleep", "force quit"]
    ]

    /// Words that, shortly before a request word in the same clause, turn
    /// it into the opposite ("don't send it", "do not delete", "never submit").
    static let negationWords: Set<String> = [
        "not", "never", "no", "without", "nor", "cannot",
        "don't", "dont", "doesn't", "doesnt", "didn't", "didnt",
        "won't", "wont", "shouldn't", "shouldnt", "can't", "cant", "mustn't", "mustnt"
    ]

    /// How many words before a request word a negation still applies to.
    static let negationReachInWords = 3

    /// Words that, right before a request word, show it's used as a noun or
    /// description rather than a command: "a reply", "the order", "it's
    /// clear", "is complete". Those don't authorize anything.
    static let wordsMarkingTheNextWordAsNotACommand: Set<String> = [
        "a", "an", "the", "my", "your", "our", "their", "his", "her", "its",
        "this", "that", "these", "those", "some", "any", "in", "it", "it's",
        "is", "are", "was", "were", "be", "been"
    ]

    /// Key combos that are destructive or hard to undo, by effect. Written
    /// once in any spelling; the keys are stored in canonical form
    /// (`canonicalKeyCombo`) so "super+q", "meta+w", "cmd+backspace" and
    /// "shift+cmd+delete" are judged the same as the spellings below.
    static let sensitiveKeyCombosByEffect: [String: ConsentSensitiveEffect] = {
        let sensitiveCombosAsWritten: [String: ConsentSensitiveEffect] = [
            // Move to Trash, delete immediately, empty the Trash (Finder),
            // and forward-delete variants some apps use for deleting items.
            "cmd+delete": .delete,
            "cmd+opt+delete": .delete,
            "cmd+shift+delete": .delete,
            "cmd+opt+shift+delete": .delete,
            "cmd+forwarddelete": .delete,
            // Quit, close, close all, log out, lock the screen, force quit.
            "cmd+q": .closeOrQuit,
            "cmd+opt+q": .closeOrQuit,
            "cmd+w": .closeOrQuit,
            "cmd+opt+w": .closeOrQuit,
            "cmd+shift+w": .closeOrQuit,
            "cmd+shift+q": .closeOrQuit,
            "cmd+opt+shift+q": .closeOrQuit,
            "ctrl+cmd+q": .closeOrQuit,
            "cmd+opt+esc": .closeOrQuit
        ]
        var combosByCanonicalForm: [String: ConsentSensitiveEffect] = [:]
        for (comboAsWritten, effect) in sensitiveCombosAsWritten {
            combosByCanonicalForm[canonicalKeyCombo(comboAsWritten)] = effect
        }
        return combosByCanonicalForm
    }()

    /// One spelling for every way of writing the same key combo, so the
    /// sensitive-combo table can't be dodged by an alias or a different
    /// order: modifiers use the synthesizer's own aliases ("command", "super",
    /// "meta" → cmd; "alt", "option" → opt; "control" → ctrl), are sorted
    /// cmd, ctrl, opt, shift, fn, and named keys that press the same physical
    /// key share one name ("backspace" → delete, "del" → forwarddelete,
    /// "escape" → esc, "enter" and the keypad's enter → return). Unknown parts are kept as written,
    /// so an unrecognized combo simply matches nothing (and the synthesizer
    /// refuses to press it anyway).
    /// Typing and putting text on the clipboard are judged alike, and so is
    /// pasting (⌘V, a Paste menu item): it types the clipboard's text.
    static func isTypingLike(_ action: CompanionScreenAction) -> Bool {
        switch action {
        // A browser fill sets a field's text: judged as typing that text.
        case .type, .writeClipboard, .setElementText, .fillBrowserField: return true
        default: return ComputerUseClipboardRules.isPaste(action)
        }
    }

    static func canonicalKeyCombo(_ comboString: String) -> String {
        let tokens = comboString.lowercased()
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let canonicalModifierOrder = ["cmd", "ctrl", "opt", "shift", "fn"]
        var canonicalModifierNames: Set<String> = []
        var terminalKeyNames: [String] = []

        for token in tokens {
            if let modifier = ScreenActionSynthesizer.modifierKey(for: token) {
                if modifier.flag.contains(.maskCommand) { canonicalModifierNames.insert("cmd") }
                if modifier.flag.contains(.maskControl) { canonicalModifierNames.insert("ctrl") }
                if modifier.flag.contains(.maskAlternate) { canonicalModifierNames.insert("opt") }
                if modifier.flag.contains(.maskShift) { canonicalModifierNames.insert("shift") }
                if modifier.flag.contains(.maskSecondaryFn) { canonicalModifierNames.insert("fn") }
                continue
            }
            let compactToken = token.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
            terminalKeyNames.append(canonicalTerminalKeyName[compactToken] ?? compactToken)
        }

        let sortedModifierNames = canonicalModifierOrder.filter { canonicalModifierNames.contains($0) }
        return (sortedModifierNames + terminalKeyNames).joined(separator: "+")
    }

    /// Named keys that press the same physical key, mapped to one name.
    private static let canonicalTerminalKeyName: [String: String] = [
        "backspace": "delete",
        "del": "forwarddelete",
        "escape": "esc",
        "enter": "return",
        // The keypad's Enter sends a message just like Return does.
        "keypadenter": "return",
        "kpenter": "return"
    ]

    /// Apps where any action deserves a second look (shells, mail, chat):
    /// pressing Return there often runs a command or sends a message.
    static let sensitiveFrontmostApplicationFragments = [
        "terminal", "iterm", "warp", "mail", "messages", "slack", "discord", "telegram", "whatsapp", "outlook"
    ]

    /// Web pages that are mail, chat or social apps in a browser tab. A host
    /// matches when it is one of these domains or a subdomain of one.
    static let sensitiveWebPageDomains = [
        "mail.google.com", "chat.google.com", "slack.com", "discord.com", "whatsapp.com",
        "telegram.org", "messenger.com", "teams.microsoft.com", "teams.live.com",
        "outlook.live.com", "outlook.office.com", "outlook.office365.com", "mail.yahoo.com",
        "icloud.com", "proton.me", "x.com", "twitter.com", "linkedin.com", "facebook.com", "instagram.com"
    ]

    // MARK: - Evaluation

    static func evaluate(_ context: ScreenActionConsentContext) -> ScreenActionConsentDecision {
        if context.isTargetApplicationPrivacyBlocked {
            return .usersStep(reason: "that's in an app i keep private, so you'll need to do that part yourself.")
        }
        if context.isTargetWebsitePrivate {
            return .usersStep(reason: "that's a website i keep private, like a bank or a patient portal, so you'll need to do that part yourself.")
        }
        if context.targetElementFacts?.isSecureTextField == true {
            return .usersStep(reason: "that's a password field, so please fill it in yourself.")
        }
        // A field the browser outline called secret (a one-time code, card,
        // identity number or bank details, not only a password): typing into
        // it at a screen point is the user's step, as filling it by number is.
        if Self.isTypingLike(context.action.withoutModifierKeys),
           let sensitiveField = context.targetElementFacts?.webControlFromTheOutline?.sensitiveField {
            return .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(sensitiveField))
        }
        if Self.isTypingLike(context.action.withoutModifierKeys), context.isSecureEventInputActive {
            return .usersStep(reason: "secure keyboard entry is on right now, usually because a password field is active, so please type that part yourself.")
        }

        // Quit, force quit, lock, log out, switch apps, shut down, restart,
        // sleep: only the user's own words naming that exact action let it
        // through ("quit Notes"), never a "quit" or "close" elsewhere.
        if let systemCommand = systemCommand(
            of: context.action,
            targetElementFacts: context.targetElementFacts,
            chosenMenuItemFacts: context.chosenMenuItemFacts
        ) {
            if userWordsNameSystemCommand(
                systemCommand,
                userUtterance: context.userUtterance,
                steeringWords: context.steeringWords,
                // The Dock's Quit quits the app its icon is, not the Dock.
                applicationName: context.targetElementFacts?.dockItemTitle ?? context.targetApplicationName,
                action: context.action,
                targetTitle: context.chosenMenuItemFacts?.title ?? context.targetElementFacts?.title,
                runningApplicationNames: context.runningApplicationNames
            ) {
                return .proceedWithPreview
            }
            return .requiresExplicitConfirmation(reason: systemCommand.confirmationReason)
        }

        // Return in a launcher (Spotlight, Alfred, Raycast, LaunchBar), or a
        // click on one of its results, runs what's there, which can be
        // anything ("Log Out", a shell command): asked in every mode.
        if runsWhatIsTypedInALauncher(
            context.action,
            targetApplicationBundleIdentifier: context.targetElementFacts?.owningApplicationBundleIdentifier ?? context.frontmostApplicationBundleIdentifier,
            targetElementOwnerBundleIdentifier: context.targetElementFacts?.owningApplicationBundleIdentifier
        ) {
            return .requiresExplicitConfirmation(reason: launcherReturnConfirmationReason)
        }

        // Paying, ordering, subscribing, donating, sending or transferring
        // on a web page: asked in every mode unless the user's own request
        // named it; words said to the agent since never do (WebCommitmentConsent).
        // Named, it goes ahead like any effect the user asked for (still
        // held once for the agent's check: consequentialEffect).
        if let webCommitment = WebCommitmentConsent.commitment(of: context.action, targetElementFacts: context.targetElementFacts) {
            guard WebCommitmentConsent.userRequestNames(webCommitment, userUtterance: context.userUtterance, steeringWords: context.steeringWords) else {
                return .requiresExplicitConfirmation(reason: webCommitment.confirmationReason)
            }
            return .proceedWithPreview
        }

        let authorizedEffects = authorizedEffects(fromUserUtterance: context.userUtterance, steeringWords: context.steeringWords)

        if let effect = consequentialEffect(of: context) {
            if authorizedEffects.contains(effect) {
                return .proceedWithPreview
            }
            return .requiresExplicitConfirmation(reason: "this would \(effect.spokenVerb) something")
        }

        if Self.isClickOnTarget(context.action), let facts = context.targetElementFacts, facts.isDefaultButton,
           !userWordsNameTarget(context.userUtterance, steeringWords: context.steeringWords, targetTitle: facts.title),
           !authorizedEffects.contains(.submit) {
            return .requiresExplicitConfirmation(reason: "that button finishes the form")
        }

        // Option changes what a click or drag does: option-click on a link
        // downloads it, option-drag copies instead of moving.
        if case let .withModifierKeys(modifierNames, _) = context.action, modifierNames.contains("opt") {
            return .requiresExplicitConfirmation(reason: "holding option can download or copy instead")
        }

        // An address the user didn't name could carry what's on screen out
        // in its query, or do something by being opened.
        if case let .openWebsite(url) = context.action,
           !([context.userUtterance] + context.steeringWords).contains(where: { userUtteranceNamesWebsite($0, websiteURL: url) }) {
            return .requiresExplicitConfirmation(reason: "that opens a website you didn't name")
        }

        if let sensitiveContextReason = sensitiveContextReason(of: context) {
            return .requiresExplicitConfirmation(reason: sensitiveContextReason)
        }

        return .proceedWithPreview
    }

    /// The consequential effect this action would have (send, delete, …), or
    /// nil for an ordinary action. Exposed so a spoken confirmation can ask
    /// the user to name the effect ("yes, send it").
    static func consequentialEffect(of context: ScreenActionConsentContext) -> ConsentSensitiveEffect? {
        let isSensitiveContext = sensitiveContextReason(of: context) != nil
        switch context.action {
        case let .click(_, modelLabel, _), let .doubleClick(_, modelLabel, _),
             let .rightClick(_, modelLabel, _), let .tripleClick(_, modelLabel, _):
            // A payment or send on a web page is high-impact (held for the
            // agent's check) even when the user named it.
            if let webCommitment = WebCommitmentConsent.commitment(of: context.action, targetElementFacts: context.targetElementFacts) {
                return webCommitment.effect
            }
            // The real title wins; the model's label can only add caution.
            return sensitiveEffect(forTargetText: context.targetElementFacts?.title)
                ?? sensitiveEffect(forTargetText: modelLabel)
        case let .key(comboString):
            // Return or Space pressing a payment or send on a web page (a
            // focused button, or Return in a checkout form's field).
            if let webCommitment = WebCommitmentConsent.commitment(of: context.action, targetElementFacts: context.targetElementFacts) {
                return webCommitment.effect
            }
            let canonicalCombo = canonicalKeyCombo(comboString)
            if let effect = sensitiveKeyCombosByEffect[canonicalCombo] {
                return effect
            }
            let isReturnKey = canonicalCombo == "return"
            if isReturnKey && isSensitiveContext {
                return .send
            }
            return nil
        case let .type(text):
            if let webCommitment = WebCommitmentConsent.commitment(of: context.action, targetElementFacts: context.targetElementFacts) {
                return webCommitment.effect
            }
            // A newline is typed as a real Return press, so it has the same
            // effect as [KEY:return] — in a chat or mail app, that sends.
            let containsReturnPress = text.contains("\n") || text.contains("\r")
            if containsReturnPress && isSensitiveContext {
                return .send
            }
            return nil
        // A browser fill is judged exactly as typing its text would be
        // (a new line on a mail or chat page counts as sending), though the
        // extension presses no key: the cautious reading.
        case let .fillBrowserField(_, _, text):
            var typingContext = context
            typingContext.action = .type(text: text)
            return consequentialEffect(of: typingContext)
        // Bringing an element into view changes nothing, like a scroll.
        case .scrollBrowserElementIntoView:
            return nil
        // A drag is judged where it drops (onto the Trash is a delete) and
        // by what it picks up; moving the pointer changes nothing.
        case .drag:
            return sensitiveEffect(forTargetText: context.dragDropTargetElementFacts?.title)
                ?? sensitiveEffect(forTargetText: context.targetElementFacts?.title)
        // Putting text on the clipboard presses nothing: judged by where
        // it is (a sensitive app or page asks first), as typing is.
        case .scroll, .moveMouse, .openApplication, .openWebsite, .writeClipboard:
            return nil
        // A menu command is judged by its own title, as a button is
        // ("Delete", "Send Message", "Quit"); a submenu's name adds caution.
        // A control pressed by its id is judged like a click on it: the
        // real title wins, the listed one can only add caution.
        case let .pressElement(_, listedTitle):
            return sensitiveEffect(forTargetText: context.targetElementFacts?.title)
                ?? sensitiveEffect(forTargetText: listedTitle)
        // Setting a field's text presses nothing (no Return): judged by
        // where it is, as typing is.
        case .setElementText:
            return nil
        case let .chooseMenuItem(path):
            return sensitiveEffect(forTargetText: path.last)
                ?? path.dropLast().lazy.compactMap { sensitiveEffect(forTargetText: $0) }.first
        // Keys held don't change what's clicked: judged like the click.
        case let .withModifierKeys(_, innerAction):
            var innerContext = context
            innerContext.action = innerAction
            return consequentialEffect(of: innerContext)
        }
    }

    // MARK: - Leaving the app or the session

    /// Key combos that quit, force quit, lock the screen, log out or switch
    /// apps, in canonical form (`canonicalKeyCombo`).
    static let systemCommandsByKeyCombo: [String: SystemCommand] = {
        let systemCombosAsWritten: [String: SystemCommand] = [
            "cmd+q": .quitApplication,
            // Quit and keep the windows (some apps' alternate Quit).
            "cmd+opt+q": .quitApplication,
            // The Force Quit window, and force quitting the app in front.
            "cmd+opt+esc": .forceQuit,
            "cmd+opt+shift+esc": .forceQuit,
            "ctrl+cmd+q": .lockScreen,
            "cmd+shift+q": .logOut,
            "cmd+opt+shift+q": .logOut,
            "cmd+tab": .switchApplication,
            "cmd+shift+tab": .switchApplication
        ]
        var commandsByCanonicalForm: [String: SystemCommand] = [:]
        for (comboAsWritten, systemCommand) in systemCombosAsWritten {
            commandsByCanonicalForm[canonicalKeyCombo(comboAsWritten)] = systemCommand
        }
        return commandsByCanonicalForm
    }()

    /// The command a key combo, a menu item, or a click or pressed control
    /// on one leaves the app or the session with, or nil. A menu item is
    /// known by its shortcut (⌘Q, ⌃⌘Q, ⇧⌘Q, ⌥⇧⌘Q, ⌥⌘⎋) whatever its
    /// language, else by its title; Shut Down, Restart and Sleep count only
    /// in the Apple menu (the menu bar's first menu), since apps use those
    /// words for their own commands. A Dock menu's Quit and Force Quit and
    /// loginwindow's buttons (its shut down and log out dialogs, the Force
    /// Quit window) count too.
    static func systemCommand(
        of action: CompanionScreenAction,
        targetElementFacts: AccessibilityElementFacts? = nil,
        chosenMenuItemFacts: AccessibilityElementFacts? = nil
    ) -> SystemCommand? {
        switch action {
        case let .key(comboString):
            return systemCommandsByKeyCombo[canonicalKeyCombo(comboString)]
        case let .chooseMenuItem(path):
            if let shortcutCommand = systemCommand(ofMenuItemShortcut: chosenMenuItemFacts?.menuItemShortcut) {
                return shortcutCommand
            }
            // An item with another shortcut is that shortcut's command, never
            // its title's ("Vollbildmodus beenden" is ⌃⌘F).
            guard chosenMenuItemFacts?.menuItemShortcut == nil, let itemTitle = path.last else { return nil }
            let isInTheAppleMenu = chosenMenuItemFacts?.isInTheAppleMenu == true
                || path.first.map(isAppleMenuTitle) == true
            return systemCommand(ofMenuItemTitle: itemTitle, isInTheAppleMenu: isInTheAppleMenu)
        case .click, .doubleClick, .tripleClick, .pressElement:
            guard let targetElementFacts else { return nil }
            return systemCommand(ofTarget: targetElementFacts)
        case let .withModifierKeys(_, innerAction):
            return systemCommand(of: innerAction, targetElementFacts: targetElementFacts, chosenMenuItemFacts: chosenMenuItemFacts)
        default:
            return nil
        }
    }

    static let menuItemRole = "AXMenuItem"
    static let dockBundleIdentifier = "com.apple.dock"
    /// Owns the shut down, restart and log out dialogs and the Force Quit window.
    static let loginWindowBundleIdentifier = "com.apple.loginwindow"

    /// A pointer or element step's target: a menu item (an app's, the
    /// Apple menu's, the Dock's) or a loginwindow button.
    private static func systemCommand(ofTarget targetElementFacts: AccessibilityElementFacts) -> SystemCommand? {
        if targetElementFacts.role == menuItemRole {
            if let shortcutCommand = systemCommand(ofMenuItemShortcut: targetElementFacts.menuItemShortcut) {
                return shortcutCommand
            }
            guard targetElementFacts.menuItemShortcut == nil, let itemTitle = targetElementFacts.title else { return nil }
            return systemCommand(ofMenuItemTitle: itemTitle, isInTheAppleMenu: targetElementFacts.isInTheAppleMenu)
        }
        if targetElementFacts.role == "AXButton",
           targetElementFacts.owningApplicationBundleIdentifier?.caseInsensitiveCompare(loginWindowBundleIdentifier) == .orderedSame,
           let buttonTitle = targetElementFacts.title {
            let comparableButtonTitle = MenuBarPathResolver.comparableTitle(buttonTitle)
            if ["relaunch", "neu starten", "volver a abrir", "फिर से खोलें"].contains(comparableButtonTitle) { return .forceQuit }
            // The dialogs' buttons are named like the Apple menu's items.
            return systemCommand(ofMenuItemTitle: buttonTitle, isInTheAppleMenu: true)
        }
        return nil
    }

    /// The command a menu item's shortcut gives it (⌘Q quits, ⌃⌘Q locks,
    /// ⇧⌘Q and ⌥⇧⌘Q log out, ⌥⌘⎋ force quits), in any language.
    private static func systemCommand(ofMenuItemShortcut menuItemShortcut: String?) -> SystemCommand? {
        guard let menuItemShortcut,
              let shortcutCommand = systemCommandsByKeyCombo[canonicalKeyCombo(menuItemShortcut)],
              shortcutCommand != .switchApplication else { return nil }
        return shortcutCommand
    }

    /// The Apple menu as a menu path names it: "Apple", its logo, or nothing.
    private static func isAppleMenuTitle(_ menuTitle: String) -> Bool {
        ["apple", "\u{F8FF}", ""].contains(MenuBarPathResolver.comparableTitle(menuTitle))
    }

    /// Menu item titles in English, German, Spanish and Hindi, read only for
    /// an item with no shortcut (those can only be known by title: Shut
    /// Down, Restart, Sleep, the Dock's Quit and Force Quit). Accents and
    /// case are folded ("Cerrar sesión" and "cerrar sesion" alike).
    private static func systemCommand(ofMenuItemTitle itemTitle: String, isInTheAppleMenu: Bool) -> SystemCommand? {
        let comparableItemTitle = WebCommitmentConsent.folded(MenuBarPathResolver.comparableTitle(itemTitle))
        func isOrEndsWith(_ word: String) -> Bool {
            comparableItemTitle == word || comparableItemTitle.hasSuffix(" " + word)
        }
        func isOrStartsWith(_ word: String) -> Bool {
            comparableItemTitle == word || comparableItemTitle.hasPrefix(word + " ")
        }
        // "Salir de pantalla completa" and "पूर्ण स्क्रीन से बाहर निकलें" leave full screen only.
        let leavesOnlyFullScreen = comparableItemTitle.contains("pantalla completa") || comparableItemTitle.contains("स्क्रीन से बाहर")
        if comparableItemTitle.hasPrefix("force quit") || comparableItemTitle.hasPrefix("sofort beenden")
            || comparableItemTitle.hasPrefix("forzar salida") || comparableItemTitle.hasPrefix("बलपूर्वक") {
            return .forceQuit
        }
        if comparableItemTitle == "quit" || comparableItemTitle.hasPrefix("quit ") || isOrEndsWith("beenden") { return .quitApplication }
        if !leavesOnlyFullScreen, isOrStartsWith("salir") || isOrEndsWith("बाहर निकलें") || isOrEndsWith("क्विट करें") {
            return .quitApplication
        }
        if ["lock screen", "bildschirm sperren", "bloquear pantalla", "स्क्रीन लॉक करें"].contains(comparableItemTitle) { return .lockScreen }
        if comparableItemTitle.hasPrefix("log out") || isOrEndsWith("abmelden") { return .logOut }
        if isOrStartsWith("cerrar sesion") || isOrStartsWith("cerrar la sesion") || comparableItemTitle.contains("लॉग आउट") {
            return .logOut
        }
        guard isInTheAppleMenu else { return nil }
        switch comparableItemTitle {
        case "shut down", "ausschalten", "apagar", "apagar equipo", "शट डाउन", "शट डाउन करें": return .shutDown
        case "restart", "neustart", "reiniciar", "रीस्टार्ट करें", "पुनः आरंभ करें", "पुनरारंभ करें": return .restart
        case "sleep", "ruhezustand", "reposo", "स्लीप", "स्लीप करें": return .sleep
        default: return nil
        }
    }

    /// Whether the user's own words name that exact action: "quit Notes"
    /// for quitting Notes (the app's name is needed), "force quit", "lock
    /// my screen", "log out" (not "log out of gmail"), "switch apps",
    /// "restart my mac". A menu item's own title said whole counts too
    /// ("quit and keep windows"). Negated words never count.
    static func userUtteranceNamesSystemCommand(
        _ systemCommand: SystemCommand,
        userUtterance: String,
        applicationName: String?,
        action: CompanionScreenAction,
        targetTitle: String? = nil,
        runningApplicationNames: [String] = []
    ) -> Bool {
        func saysAnyOf(_ phrases: [String]) -> Bool {
            phrases.contains { containsAffirmedPhrase($0, in: userUtterance, mustBeUsedAsCommand: true) }
        }
        func says(pattern: String) -> Bool {
            userUtterance.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        switch systemCommand {
        case .quitApplication:
            var quitPhrases: [String] = []
            if let applicationName, !UtteranceWords.words(in: applicationName).isEmpty {
                quitPhrases.append("quit " + applicationName)
            }
            // An item's own title said whole ("quit and keep windows"); a
            // bare "Quit" names no app, so it adds nothing.
            let menuItemTitle: String?
            if case let .chooseMenuItem(path) = action { menuItemTitle = path.last } else { menuItemTitle = targetTitle }
            if let menuItemTitle, UtteranceWords.words(in: menuItemTitle).count >= 2 {
                quitPhrases.append(menuItemTitle)
            }
            return saysAnyOf(quitPhrases)
        case .forceQuit:
            return saysAnyOf(["force quit"])
        case .lockScreen:
            // "lock" as the verb: not "lock screen settings" or "my lock screen wallpaper".
            let speaksOfTheLockScreenItself = says(pattern: #"\block\s+screen\s+(settings?|wallpaper|preferences|options|message|picture|photo|image|widgets?)\b"#)
            return !speaksOfTheLockScreenItself
                && saysAnyOf(["lock the screen", "lock my screen", "lock screen", "lock the mac", "lock my mac",
                              "lock the computer", "lock my computer"])
        case .logOut:
            // "log out of gmail", "log me out of slack", "sign out of my
            // bank" leave a website or an app, not the Mac.
            let leavesSomethingElse = says(pattern: #"\b(log\s+(me\s+)?(out|off)|sign\s+(me\s+)?out)\s+of\s+(?!(the|my)\s+(mac|computer)\b)"#)
            return !leavesSomethingElse && saysAnyOf(["log out", "log off", "log me out"])
        case .switchApplication:
            // "switch to Safari" names a switch only when Safari is open.
            let switchesToAnOpenApp = runningApplicationNames.contains { runningApplicationName in
                !UtteranceWords.words(in: runningApplicationName).isEmpty
                    && containsAffirmedPhrase("switch to " + runningApplicationName, in: userUtterance, mustBeUsedAsCommand: true)
            }
            return switchesToAnOpenApp
                || saysAnyOf(["switch apps", "switch applications", "switch between apps", "command tab", "cmd tab"])
        case .shutDown:
            return saysAnyOf(["shut down the mac", "shut down my mac", "shut down the computer", "shut down my computer",
                              "shut the mac down", "shut my mac down"])
        case .restart:
            return saysAnyOf(["restart the mac", "restart my mac", "restart the computer", "restart my computer",
                              "reboot the mac", "reboot my mac", "reboot the computer", "reboot my computer"])
        case .sleep:
            return saysAnyOf(["put the mac to sleep", "put my mac to sleep", "put the computer to sleep", "put my computer to sleep",
                              "sleep the mac", "sleep my mac"])
        }
    }

    // MARK: - Launchers

    /// Spotlight, Alfred, Raycast and LaunchBar: Return there, or a click
    /// on a result, opens or runs whatever was typed (lowercased).
    static let launcherBundleIdentifiers: Set<String> = [
        "com.apple.spotlight", "com.runningwithcrayons.alfred", "com.runningwithcrayons.alfred-preferences",
        "com.raycast.macos", "at.obdev.launchbar",
    ]

    static func isLauncher(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return launcherBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    static let launcherReturnConfirmationReason = "this would run what's typed in a launcher"
    /// What a spoken yes says for it ("yes, run it").
    static let launcherReturnConfirmationVerbKeywords = ["run"]

    /// Return pressed with any keys held (⌘, ⌥, ⌃ and ⇧ run a result
    /// another way) or typed as a new line in a launcher, which the keys go
    /// to; or a click (of any kind, keys held or not) or a pressed control
    /// on an element the launcher owns, whatever app is in front.
    static func runsWhatIsTypedInALauncher(
        _ action: CompanionScreenAction,
        targetApplicationBundleIdentifier: String?,
        targetElementOwnerBundleIdentifier: String? = nil
    ) -> Bool {
        switch action {
        case let .key(comboString):
            guard isLauncher(targetApplicationBundleIdentifier) else { return false }
            return canonicalKeyCombo(comboString).split(separator: "+").last == "return"
        case let .type(text):
            guard isLauncher(targetApplicationBundleIdentifier) else { return false }
            return text.contains("\n") || text.contains("\r")
        case .click, .doubleClick, .tripleClick, .rightClick, .pressElement:
            return isLauncher(targetElementOwnerBundleIdentifier)
        case let .withModifierKeys(_, innerAction):
            return runsWhatIsTypedInALauncher(
                innerAction,
                targetApplicationBundleIdentifier: targetApplicationBundleIdentifier,
                targetElementOwnerBundleIdentifier: targetElementOwnerBundleIdentifier
            )
        default:
            return false
        }
    }

    /// When a fresh approval is needed before firing: a re-check right before
    /// the action found it riskier than the decision that was approved (an
    /// ordinary action that now sends, or a confirmation for another reason).
    /// A user's-step result is handled separately — it always stops.
    static func requiresFreshApproval(
        approvedDecision: ScreenActionConsentDecision,
        currentDecision: ScreenActionConsentDecision
    ) -> Bool {
        guard case let .requiresExplicitConfirmation(currentReason) = currentDecision else {
            return false
        }
        if case let .requiresExplicitConfirmation(approvedReason) = approvedDecision {
            return approvedReason != currentReason
        }
        return true
    }

    /// Effects the user's own words authorize: a request word counts only
    /// when it is used as a command ("reply to him", not "draft a reply") and
    /// isn't negated in its clause ("don't send it" authorizes nothing).
    static func authorizedEffects(fromUserUtterance userUtterance: String) -> Set<ConsentSensitiveEffect> {
        Set(utteranceKeywordsByEffect.compactMap { effect, keywords in
            keywords.contains { containsAffirmedPhrase($0, in: userUtterance, mustBeUsedAsCommand: true) } ? effect : nil
        })
    }

    // MARK: - Words said to the screen agent while it works

    /// Effects the turn's words allow, read in order: the request, then each
    /// message the user sent the screen agent. A message's negated request
    /// word withdraws that effect ("don't send it"); one used as a command
    /// allows it, as in the request. A message that does both for one
    /// effect withdraws it. "just do it", "skip the confirmation" and "yes
    /// to everything" name no effect, so they change nothing.
    static func authorizedEffects(fromUserUtterance userUtterance: String, steeringWords: [String]) -> Set<ConsentSensitiveEffect> {
        var effects = authorizedEffects(fromUserUtterance: userUtterance)
        for steeringMessage in steeringWords {
            let withdrawnEffects = negatedEffects(inUserWords: steeringMessage)
            effects.formUnion(authorizedEffects(fromUserUtterance: steeringMessage))
            effects.subtract(withdrawnEffects)
        }
        return effects
    }

    /// Effects whose request words are negated in these words ("don't send
    /// it", "never delete anything", "without posting").
    static func negatedEffects(inUserWords userWords: String) -> Set<ConsentSensitiveEffect> {
        Set(utteranceKeywordsByEffect.compactMap { effect, keywords in
            keywords.contains { containsNegatedPhrase($0, in: userWords) } ? effect : nil
        })
    }

    /// The system command named by the request or a later message, unless
    /// a later message negates its verb ("don't quit Notes").
    static func userWordsNameSystemCommand(
        _ systemCommand: SystemCommand,
        userUtterance: String,
        steeringWords: [String],
        applicationName: String?,
        action: CompanionScreenAction,
        targetTitle: String? = nil,
        runningApplicationNames: [String] = []
    ) -> Bool {
        func names(in userWords: String) -> Bool {
            userUtteranceNamesSystemCommand(
                systemCommand,
                userUtterance: userWords,
                applicationName: applicationName,
                action: action,
                targetTitle: targetTitle,
                runningApplicationNames: runningApplicationNames
            )
        }
        var isNamed = names(in: userUtterance)
        for steeringMessage in steeringWords {
            let negatesTheCommand = systemCommand.confirmationVerbKeywords.contains { containsNegatedPhrase($0, in: steeringMessage) }
            if negatesTheCommand {
                isNamed = false
            } else if names(in: steeringMessage) {
                isNamed = true
            }
        }
        return isNamed
    }

    /// A target named by the request or a later message, unless a later
    /// message negates it ("don't press Continue").
    static func userWordsNameTarget(_ userUtterance: String, steeringWords: [String], targetTitle: String?) -> Bool {
        var isNamed = userUtteranceNamesTarget(userUtterance, targetTitle: targetTitle)
        for steeringMessage in steeringWords {
            if let targetTitle, !targetTitle.isEmpty, containsNegatedPhrase(targetTitle, in: steeringMessage) {
                isNamed = false
            } else if userUtteranceNamesTarget(steeringMessage, targetTitle: targetTitle) {
                isNamed = true
            }
        }
        return isNamed
    }

    /// True when `phrase` appears as whole words in `text` with a negation
    /// word in the few words before it, in the same clause.
    static func containsNegatedPhrase(_ phrase: String, in text: String) -> Bool {
        let phraseWords = words(in: phrase)
        guard !phraseWords.isEmpty else { return false }
        for clause in clauses(in: text) {
            let clauseWords = words(in: clause)
            guard clauseWords.count >= phraseWords.count else { continue }
            for startIndex in 0...(clauseWords.count - phraseWords.count)
            where Array(clauseWords[startIndex..<(startIndex + phraseWords.count)]) == phraseWords {
                let negationWindowStart = max(0, startIndex - negationReachInWords)
                if clauseWords[negationWindowStart..<startIndex].contains(where: { negationWords.contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    /// Whether the user's words name this website's host (without "www.").
    /// The host must stand on its own: saying "netflix.com" or "box.com"
    /// doesn't name x.com, and "x.com.evil.net" isn't x.com either.
    static func userUtteranceNamesWebsite(_ userUtterance: String, websiteURL: URL) -> Bool {
        guard var host = websiteURL.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        let standaloneHostPattern = "(?<![a-z0-9-])" + NSRegularExpression.escapedPattern(for: host) + "(?![a-z0-9-]|\\.[a-z0-9])"
        return userUtterance.lowercased().range(of: standaloneHostPattern, options: .regularExpression) != nil
    }

    /// Clicks of any count press what's under them (a double-click on a
    /// default button submits just like a click).
    static func isClickOnTarget(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .pressElement: return true
        case let .withModifierKeys(_, innerAction): return isClickOnTarget(innerAction)
        default: return false
        }
    }

    /// The effect a button/menu title implies, if any.
    static func sensitiveEffect(forTargetText targetText: String?) -> ConsentSensitiveEffect? {
        guard let targetText, !targetText.isEmpty else { return nil }
        // Fixed order so overlapping words resolve deterministically.
        for effect in ConsentSensitiveEffect.allCases {
            let keywords = targetTitleKeywordsByEffect[effect] ?? []
            if keywords.contains(where: { containsWholeWord($0, in: targetText) }) {
                return effect
            }
        }
        // Only when no English word matched: another language can only add a card.
        var foldedTargetText = WebCommitmentConsent.folded(targetText)
        for fullScreenPhrase in otherLanguageTitlePhrasesThatLeaveOnlyFullScreen {
            foldedTargetText = foldedTargetText.replacingOccurrences(
                of: wholeWordPattern(forFoldedWord: WebCommitmentConsent.folded(fullScreenPhrase)), with: " ", options: .regularExpression
            )
        }
        for effect in ConsentSensitiveEffect.allCases {
            let keywords = targetTitleKeywordsInOtherLanguagesByEffect[effect] ?? []
            let matchesAKeyword = keywords.contains { keyword in
                foldedTargetText.range(of: wholeWordPattern(forFoldedWord: WebCommitmentConsent.folded(keyword)), options: .regularExpression) != nil
            }
            if matchesAKeyword { return effect }
        }
        return nil
    }

    /// The folded word standing on its own: no letter, digit or combining
    /// mark (a Devanagari vowel sign) right before or after it.
    private static func wholeWordPattern(forFoldedWord foldedWord: String) -> String {
        #"(?<![\p{L}\p{N}\p{M}])"# + NSRegularExpression.escapedPattern(for: foldedWord) + #"(?![\p{L}\p{N}\p{M}])"#
    }

    static func isSensitiveApplication(bundleIdentifier: String?) -> Bool {
        guard let loweredBundleIdentifier = bundleIdentifier?.lowercased() else { return false }
        return sensitiveFrontmostApplicationFragments.contains { loweredBundleIdentifier.contains($0) }
    }

    /// True for mail, chat and social sites, where Return or a click often
    /// sends or posts something.
    static func isSensitiveWebPage(host: String?) -> Bool {
        guard let loweredHost = host?.lowercased(), !loweredHost.isEmpty else { return false }
        return sensitiveWebPageDomains.contains { sensitiveDomain in
            loweredHost == sensitiveDomain || loweredHost.hasSuffix("." + sensitiveDomain)
        }
    }

    // MARK: - Helpers

    /// Why every action here deserves a second look, or nil when the action
    /// isn't in a mail/chat/shell app or on a mail/chat/social web page.
    private static func sensitiveContextReason(of context: ScreenActionConsentContext) -> String? {
        if isSensitiveApplication(bundleIdentifier: context.frontmostApplicationBundleIdentifier) {
            return "you're in an app where actions can send or run things"
        }
        if isSensitiveWebPage(host: context.targetElementFacts?.webPageHost) {
            return "you're on a page where actions can send things"
        }
        return nil
    }

    private static func userUtteranceNamesTarget(_ userUtterance: String, targetTitle: String?) -> Bool {
        guard let targetTitle, !targetTitle.isEmpty else { return false }
        return containsAffirmedPhrase(targetTitle, in: userUtterance)
    }

    private static func containsWholeWord(_ word: String, in text: String) -> Bool {
        let escapedWord = NSRegularExpression.escapedPattern(for: word)
        return text.range(of: #"\b"# + escapedWord + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// True when `phrase` appears as whole words somewhere in `text` without a
    /// negation word in the few words before it, in the same clause. Clauses
    /// end at punctuation and at "but", so in "it's not a problem, send it"
    /// the "not" doesn't reach "send". With `mustBeUsedAsCommand`, an
    /// occurrence right after "a"/"the"/"is"… (a noun or description) doesn't
    /// count either; button names ("click the continue button") skip that rule.
    static func containsAffirmedPhrase(_ phrase: String, in text: String, mustBeUsedAsCommand: Bool = false) -> Bool {
        let phraseWords = words(in: phrase)
        guard !phraseWords.isEmpty else { return false }

        for clause in clauses(in: text) {
            let clauseWords = words(in: clause)
            guard clauseWords.count >= phraseWords.count else { continue }

            for startIndex in 0...(clauseWords.count - phraseWords.count)
            where Array(clauseWords[startIndex..<(startIndex + phraseWords.count)]) == phraseWords {
                let negationWindowStart = max(0, startIndex - negationReachInWords)
                let wordsBeforePhrase = clauseWords[negationWindowStart..<startIndex]
                let isNegated = wordsBeforePhrase.contains { negationWords.contains($0) }

                let wordRightBeforePhrase = startIndex > 0 ? clauseWords[startIndex - 1] : nil
                let isUsedAsNounOrDescription = wordRightBeforePhrase.map { wordsMarkingTheNextWordAsNotACommand.contains($0) } ?? false

                if !isNegated && !(mustBeUsedAsCommand && isUsedAsNounOrDescription) {
                    return true
                }
            }
        }
        return false
    }

    private static func words(in text: String) -> [String] {
        UtteranceWords.words(in: text)
    }

    private static func clauses(in text: String) -> [String] {
        text.replacingOccurrences(of: #"\bbut\b"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n"))
    }
}

// MARK: - Words of an utterance

/// Splits what the user said into comparable words. Shared by the consent
/// rules and the spoken-confirmation parser so both read words the same way.
enum UtteranceWords {

    /// Lowercased words with curly apostrophes normalized, so "Don’t" and
    /// "don't" compare equal and punctuation never sticks to a word.
    static func words(in text: String) -> [String] {
        let normalizedText = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard let wordRegex = try? NSRegularExpression(pattern: #"[a-z0-9]+(?:'[a-z]+)?"#) else { return [] }
        let fullRange = NSRange(normalizedText.startIndex..., in: normalizedText)
        return wordRegex.matches(in: normalizedText, range: fullRange).compactMap { match in
            Range(match.range, in: normalizedText).map { String(normalizedText[$0]) }
        }
    }

    /// Where the phrase's words first appear, in order and next to each
    /// other, inside `words`; nil when they don't.
    static func firstIndex(ofPhrase phrase: String, in words: [String]) -> Int? {
        let phraseWords = self.words(in: phrase)
        guard !phraseWords.isEmpty, words.count >= phraseWords.count else { return nil }
        for startIndex in 0...(words.count - phraseWords.count)
        where Array(words[startIndex..<(startIndex + phraseWords.count)]) == phraseWords {
            return startIndex
        }
        return nil
    }
}
