//
//  KitEffectInference.swift
//  elfhub
//
//  What a kit command does to the world, as elfhub reads it: the effects a
//  Kit Spec command declares (Kit Spec §5) together with the ones elfhub
//  finds in its code itself — never only the kit's word. A command whose
//  effects include publish, message, purchase, delete or account is
//  high-impact: it runs only after the user allows it on the approval card,
//  every run (KitTool, KitCommandRunEffect, enforced in KitCommandRunner).
//
//  The reading is plain and explainable; each effect it finds records the
//  rule that fired and what it saw ("its page code presses “Send”"):
//   - page code that may press or change its page (KitPageCodeRules) and
//     names a control by a high-impact word: a text it compares, an
//     aria-label, title, value, name or alt in a selector, a regular
//     expression's words, or the words of a control's class, id or test id
//     (`.msg-form__send-button`, `#delete-btn`, `[data-testid="tweetButton"]`:
//     kebab, snake, BEM and camel case split; only on a button, role=button
//     or type=submit, or a token that says button, btn, cta, submit or
//     action, so `div.post-card` names no job), or of an element the code
//     clicks or submits (.click(), .submit(), .requestSubmit(), a dispatched
//     click or submit event) in the same expression as its querySelector,
//     closest or elfhub find/findAll/waitFor, or through a variable assigned
//     that selection in the same script — then only a name that starts with
//     its job (`.send`, `#remove`, `form.post-form`; `.feed-post` is a
//     post in the feed). Send words (WebCommitmentConsent's, several
//     languages) are message; pay, buy, order, book, donate and transfer
//     are purchase; post, publish, share, comment are publish; delete,
//     remove, trash are delete; deactivating or closing an account and
//     changing its password or email are account;
//   - a screen command's `elfhub act` steps: a click on, a drag onto or a
//     menu item named with those words, or ⌘⌫ (Move to Trash);
//   - a terminal command's script (lines continued with a backslash read
//     as one, a heredoc as the input of the command that opened it, or as
//     commands for `sh <<EOF`): rm, rmdir, unlink, srm, shred or trash
//     (also through xargs or find -exec, and find -delete) on a path outside
//     its own scratch folder (anything but a plain relative path, $TMPDIR,
//     /tmp, /private/tmp or a file it made with mktemp); mail, mailx, sendmail; git push, npm/yarn/pnpm publish, gh …
//     create/comment (publish) and delete; curl -X DELETE; an osascript whose
//     words say send or delete;
//   - an agent command's brief and description, by the same words.
//  A chain has every effect of its steps.
//
//  What it can't see, and a declared effect covers (the check's review
//  fails a Kit Spec kit whose declared effects understate its code): page
//  code that builds its selectors or texts at run time (from inputs, by
//  joining strings), a control whose class or id names no job
//  (`.btn-primary`, `#b3`), one neither marked as a control nor clicked in
//  a way it follows (a selection passed to a function, put in an array or
//  looped over, a variable copied or reassigned, an element reached from
//  another by children or parentElement; a plain id given to
//  getElementById is read as any plain string is), a key press that sends
//  (Return in a message box),
//  scripts that reach a program through a variable, a function or another
//  language's code, and screen steps that find their control by a DOM id or
//  a point. So a format-1 kit (which declares nothing) is only as
//  high-impact as its code plainly shows.
//

import Foundation

nonisolated extension KitEffect {
    /// The five that ask the user every run (Kit Spec §5: "yes, every run").
    static let highImpactEffects: [KitEffect] = [.publish, .message, .purchase, .delete, .account]

    var isHighImpact: Bool {
        Self.highImpactEffects.contains(self)
    }

    // Not localized: the model reads it (a card's plain words, a refusal).
    /// What it does, as the end of "a kit command that …".
    var plainWords: String {
        switch self {
        case .read: return "reads"
        case .navigate: return "opens pages"
        case .fill: return "fills in fields"
        case .submit: return "submits forms"
        case .upload: return "uploads files"
        case .download: return "downloads files"
        case .localFiles: return "uses files on your Mac"
        case .network: return "reaches the internet"
        case .publish: return "posts publicly"
        case .message: return "sends messages"
        case .purchase: return "spends money"
        case .delete: return "deletes things"
        case .account: return "changes account settings"
        }
    }

    /// The same words in the app's language, for the card and Settings › Kits.
    var shownWords: String {
        switch self {
        case .read: return String(localized: "reads", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .navigate: return String(localized: "opens pages", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .fill: return String(localized: "fills in fields", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .submit: return String(localized: "submits forms", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .upload: return String(localized: "uploads files", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .download: return String(localized: "downloads files", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .localFiles: return String(localized: "uses files on your Mac", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .network: return String(localized: "reaches the internet", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .publish: return String(localized: "posts publicly", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .message: return String(localized: "sends messages", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .purchase: return String(localized: "spends money", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .delete: return String(localized: "deletes things", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        case .account: return String(localized: "changes account settings", comment: "Kit command effect, completing “It …” (Settings › Kits, approval card).")
        }
    }

    /// Effects in Kit Spec's order, each once.
    static func ordered(_ effects: some Sequence<KitEffect>) -> [KitEffect] {
        let effectSet = Set(effects)
        return allCases.filter(effectSet.contains)
    }
}

/// Which of elfhub's readings found an effect.
nonisolated enum KitEffectInferenceRule: String, Codable, Sendable {
    case pageCodePressesAControlNamedForIt
    case screenStepPressesAControlNamedForIt
    case screenStepPressesMoveToTrashKeys
    case scriptRemovesFilesOutsideItsScratchFolder
    case scriptSendsMail
    case scriptPublishes
    case scriptSendsADeleteRequest
    case appleScriptSaysIt
    case agentBriefSaysIt
    case chainStepHasIt
}

/// One effect elfhub found in a command, with the rule and what it saw.
nonisolated struct KitInferredEffect: Equatable, Sendable {
    let effect: KitEffect
    let rule: KitEffectInferenceRule
    /// What the rule saw, as written in the code ("Send", "rm", "git push").
    let evidence: String

    // Not localized: the model reads it.
    var explanation: String {
        switch rule {
        case .pageCodePressesAControlNamedForIt: return "its page code presses “\(evidence)”"
        case .screenStepPressesAControlNamedForIt: return "a screen step presses “\(evidence)”"
        case .screenStepPressesMoveToTrashKeys: return "a screen step presses \(evidence), which moves things to the Trash"
        case .scriptRemovesFilesOutsideItsScratchFolder: return "its script removes files with \(evidence)"
        case .scriptSendsMail: return "its script sends mail with \(evidence)"
        case .scriptPublishes: return "its script runs \(evidence)"
        case .scriptSendsADeleteRequest: return "its script sends a DELETE request with \(evidence)"
        case .appleScriptSaysIt: return "its AppleScript says “\(evidence)”"
        case .agentBriefSaysIt: return "its brief says “\(evidence)”"
        case .chainStepHasIt: return "its step \(evidence) does"
        }
    }

    /// The same in the app's language, for Settings › Kits.
    var shownExplanation: String {
        let shownEvidence = evidence
        switch rule {
        case .pageCodePressesAControlNamedForIt:
            return String(localized: "its page code presses “\(shownEvidence)”", comment: "Settings › Kits: why elfhub counts an effect; the control's name.")
        case .screenStepPressesAControlNamedForIt:
            return String(localized: "a screen step presses “\(shownEvidence)”", comment: "Settings › Kits: why elfhub counts an effect; the control's name.")
        case .screenStepPressesMoveToTrashKeys:
            return String(
                localized: "a screen step presses \(shownEvidence), which moves things to the Trash",
                comment: "Settings › Kits: why elfhub counts an effect; the keys (⌘⌫)."
            )
        case .scriptRemovesFilesOutsideItsScratchFolder:
            return String(localized: "its script removes files with \(shownEvidence)", comment: "Settings › Kits: why elfhub counts an effect; the program (rm).")
        case .scriptSendsMail:
            return String(localized: "its script sends mail with \(shownEvidence)", comment: "Settings › Kits: why elfhub counts an effect; the program (mail).")
        case .scriptPublishes:
            return String(localized: "its script runs \(shownEvidence)", comment: "Settings › Kits: why elfhub counts an effect; the command (git push).")
        case .scriptSendsADeleteRequest:
            return String(localized: "its script sends a DELETE request with \(shownEvidence)", comment: "Settings › Kits: why elfhub counts an effect; the program (curl).")
        case .appleScriptSaysIt:
            return String(localized: "its AppleScript says “\(shownEvidence)”", comment: "Settings › Kits: why elfhub counts an effect; the AppleScript's word.")
        case .agentBriefSaysIt:
            return String(localized: "its brief says “\(shownEvidence)”", comment: "Settings › Kits: why elfhub counts an effect; the brief's word.")
        case .chainStepHasIt:
            return String(localized: "its step \(shownEvidence) does", comment: "Settings › Kits: why elfhub counts an effect of a chain; the step (kit/command).")
        }
    }
}

/// A command's effects: what it declares, what elfhub found, and together.
nonisolated struct KitCommandEffects: Equatable, Sendable {
    /// What a Kit Spec command's command.json says; none for format 1.
    let declared: [KitEffect]
    /// What elfhub found in its code (or a chain's steps), each with its rule.
    let inferred: [KitInferredEffect]

    /// Declared ∪ inferred, in Kit Spec's order.
    var all: [KitEffect] {
        KitEffect.ordered(declared + inferred.map(\.effect))
    }

    /// The ones that ask the user every run.
    var highImpact: [KitEffect] {
        all.filter(\.isHighImpact)
    }

    static let none = KitCommandEffects(declared: [], inferred: [])
}

nonisolated enum KitEffectInference {

    /// A command's effects, given its code (run.sh, run.js; nil for kinds
    /// without code). A chain's steps are read by `effects(of:in:library:)`.
    static func effects(of command: KitCommand, code: String?) -> KitCommandEffects {
        let declared = command.format.isKitSpec ? KitEffect.ordered(command.effects) : []
        var inferred: [KitInferredEffect] = []
        switch command.kind {
        case .page:
            inferred = inferredFromPageCode(code ?? "")
        case .terminal:
            inferred = inferredFromScript(code ?? "", readsScreenSteps: false)
        case .screen:
            inferred = inferredFromScript(code ?? "", readsScreenSteps: true)
        case .agent:
            inferred = inferredFromBrief(command.description + "\n" + command.body)
        case .chain:
            inferred = []
        }
        return KitCommandEffects(declared: declared, inferred: uniqueByEffect(inferred))
    }

    /// The command's effects as its files are now: its code read through the
    /// library, and a chain's steps' effects as its own (one level: a chain
    /// never runs another).
    @MainActor
    static func effects(of command: KitCommand, in kit: Kit, library: KitLibrary) -> KitCommandEffects {
        guard command.kind == .chain else {
            let code = KitCommandReference(kitSlug: kit.slug, commandSlug: command.slug).flatMap { commandReference in
                command.kind.codeFileName == nil ? nil : library.readScript(of: commandReference)
            }
            return effects(of: command, code: code)
        }
        var stepEffects: [KitInferredEffect] = []
        for chainStep in command.chainSteps {
            guard let (stepKit, stepCommand) = library.command(chainStep.commandReference), stepCommand.kind != .chain else { continue }
            for stepEffect in effects(of: stepCommand, in: stepKit, library: library).all {
                stepEffects.append(KitInferredEffect(effect: stepEffect, rule: .chainStepHasIt, evidence: chainStep.commandReference.description))
            }
        }
        let declared = command.format.isKitSpec ? KitEffect.ordered(command.effects) : []
        return KitCommandEffects(declared: declared, inferred: uniqueByEffect(stepEffects))
    }

    /// Effects in English words for the model ("sends messages and deletes things").
    static func plainWordsList(_ effects: [KitEffect]) -> String {
        let effectWords = KitEffect.ordered(effects).map(\.plainWords)
        guard effectWords.count > 1, let lastWords = effectWords.last else { return effectWords.first ?? "" }
        return effectWords.dropLast().joined(separator: ", ") + " and " + lastWords
    }

    /// The first finding for each effect, in Kit Spec's order.
    private static func uniqueByEffect(_ inferredEffects: [KitInferredEffect]) -> [KitInferredEffect] {
        KitEffect.allCases.compactMap { effect in inferredEffects.first { $0.effect == effect } }
    }

    // MARK: Words that name a high-impact control

    private static let publishWords = [
        "post", "post now", "publish", "publish now", "share", "share now", "tweet", "repost", "retweet", "comment", "post comment",
        "veröffentlichen", "publizieren", "teilen", "posten", "publicar", "compartir", "publier", "partager", "pubblica",
        "condividi", "publiceren", "delen", "पोस्ट करें", "प्रकाशित करें", "शेयर करें",
    ]
    private static let deleteWords = [
        "delete", "delete now", "remove", "trash", "move to trash", "move to bin", "erase", "discard",
        "löschen", "entfernen", "in den papierkorb", "eliminar", "borrar", "quitar", "supprimer", "effacer", "elimina", "cancella",
        "verwijderen", "हटाएं", "हटाएँ", "मिटाएं", "मिटाएँ",
    ]
    private static let accountWords = [
        "deactivate", "deactivate account", "close account", "close your account", "delete account", "delete your account",
        "change password", "change your password", "change email", "change your email", "konto löschen", "passwort ändern",
        "desactivar cuenta", "eliminar cuenta", "cambiar contraseña", "supprimer le compte", "changer le mot de passe",
    ]

    /// The high-impact effects a control's name says it has ("Send" →
    /// message, "Delete account" → delete and account); none for "Show more",
    /// "Order history" or "Send code".
    static func highImpactEffects(namedBy controlText: String) -> [KitEffect] {
        let trimmedText = controlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, trimmedText.count <= 120 else { return [] }
        var effects: [KitEffect] = []
        let commitmentWordSurroundings = WebCommitmentConsent.CommitmentWordSurroundings(isAButton: true, moneyIsAround: false)
        switch WebCommitmentConsent.commitment(inText: trimmedText, surroundings: commitmentWordSurroundings) {
        case .send?: effects.append(.message)
        case .some: effects.append(.purchase)
        case nil: break
        }
        // "Send code" and "Order history" are taken out by the commitment reading; the same holds here.
        let foldedText = WebCommitmentConsent.folded(trimmedText)
        if publishWords.contains(where: { containsWholeWords(WebCommitmentConsent.folded($0), in: foldedText) }) { effects.append(.publish) }
        if deleteWords.contains(where: { containsWholeWords(WebCommitmentConsent.folded($0), in: foldedText) }) { effects.append(.delete) }
        if accountWords.contains(where: { containsWholeWords(WebCommitmentConsent.folded($0), in: foldedText) }) { effects.append(.account) }
        return KitEffect.ordered(effects)
    }

    private static func containsWholeWords(_ foldedWords: String, in foldedText: String) -> Bool {
        let escapedWords = NSRegularExpression.escapedPattern(for: foldedWords)
        return foldedText.range(of: #"(?<![\p{L}\p{N}])"# + escapedWords + #"(?![\p{L}\p{N}])"#, options: .regularExpression) != nil
    }

    // MARK: Page code

    private static func inferredFromPageCode(_ pageCode: String) -> [KitInferredEffect] {
        // Code that presses nothing and changes nothing only reads, whatever it names.
        guard KitPageCodeRules.pageCodeMayChangeThePage(pageCode) else { return [] }
        var inferredEffects: [KitInferredEffect] = []
        for controlText in controlTextsNamed(inPageCode: pageCode) {
            for effect in highImpactEffects(namedBy: controlText) {
                inferredEffects.append(KitInferredEffect(effect: effect, rule: .pageCodePressesAControlNamedForIt, evidence: controlText))
            }
        }
        // A control named for its job in its class, id or test id: `.msg-form__send-button`, `#delete-btn`.
        for selectorToken in controlSelectorTokens(inPageCode: pageCode) {
            for effect in highImpactEffects(namedBySelectorToken: selectorToken) {
                inferredEffects.append(KitInferredEffect(effect: effect, rule: .pageCodePressesAControlNamedForIt, evidence: selectorToken))
            }
        }
        // An element the code clicks or submits is a control whatever its class says: `querySelector('.send').click()`.
        for elementToken in clickedOrSubmittedElementTokens(inPageCode: pageCode) {
            for effect in highImpactEffects(namedByAClickedElementsToken: elementToken) {
                inferredEffects.append(KitInferredEffect(effect: effect, rule: .pageCodePressesAControlNamedForIt, evidence: elementToken))
            }
        }
        return inferredEffects
    }

    /// String literals in page code that read as a control's visible name, an
    /// accessible name in a selector, and the words of regular expressions.
    static func controlTextsNamed(inPageCode pageCode: String) -> [String] {
        var controlTexts: [String] = []
        for literalText in stringLiterals(inCode: pageCode) {
            if looksLikeASelector(literalText) {
                controlTexts += namedAttributeValues(inSelector: literalText)
            } else if literalText.count <= 80, literalText.contains(where: \.isLetter) {
                controlTexts.append(literalText)
            }
        }
        controlTexts += regularExpressionWords(inCode: pageCode)
        return controlTexts
    }

    /// Words in a class or id that say the element is a control.
    private static let controlWordsInSelectors: Set<String> = ["button", "btn", "cta", "submit", "action"]
    /// Elements that are controls whatever their class says.
    private static let controlElementNames: Set<String> = ["button"]

    private static let selectorClassOrIdExpression = try! NSRegularExpression(pattern: #"[.#]((?:[A-Za-z0-9_-]|\\.)+)"#)
    private static let selectorTestIdExpression = try! NSRegularExpression(
        pattern: #"\[\s*(?:data-testid|data-test-id|data-test|data-qa|data-cy|id|class)\s*[~|^$*]?=\s*(?:"([^"]*)"|'([^']*)'|([^\]\s]+))"#,
        options: [.caseInsensitive]
    )
    private static let selectorControlRoleExpression = try! NSRegularExpression(
        pattern: #"\[\s*(?:role\s*=\s*["']?button|type\s*=\s*["']?submit)"#,
        options: [.caseInsensitive]
    )

    /// The class, id and test-id tokens of each selector part that is a
    /// control: the element is a button (or role=button, type=submit), or the
    /// token itself says button, btn, cta, submit or action. A class about
    /// content on something else (`div.post-card`) names no job.
    static func controlSelectorTokens(inPageCode pageCode: String) -> [String] {
        var selectorTokens: [String] = []
        for literalText in stringLiterals(inCode: pageCode) where looksLikeASelector(literalText) {
            let selectorParts = literalText.components(separatedBy: CharacterSet(charactersIn: " >+~,\n\t"))
            for selectorPart in selectorParts where !selectorPart.isEmpty {
                let partRange = NSRange(selectorPart.startIndex..., in: selectorPart)
                let elementName = String(selectorPart.prefix { $0.isLetter || $0.isNumber || $0 == "-" }).lowercased()
                let partIsAControl = controlElementNames.contains(elementName)
                    || selectorControlRoleExpression.firstMatch(in: selectorPart, range: partRange) != nil
                for partToken in classIdAndTestIdTokens(inSelectorPart: selectorPart) {
                    let tokenSaysItIsAControl = !Set(identifierWords(partToken)).isDisjoint(with: controlWordsInSelectors)
                    if partIsAControl || tokenSaysItIsAControl { selectorTokens.append(partToken) }
                }
            }
        }
        return selectorTokens
    }

    /// One compound selector's class, id and test-id values (`button.send#go` → send, go).
    private static func classIdAndTestIdTokens(inSelectorPart selectorPart: String) -> [String] {
        let partRange = NSRange(selectorPart.startIndex..., in: selectorPart)
        var partTokens: [String] = selectorClassOrIdExpression.matches(in: selectorPart, range: partRange).compactMap { tokenMatch in
            Range(tokenMatch.range(at: 1), in: selectorPart).map { String(selectorPart[$0]) }
        }
        partTokens += selectorTestIdExpression.matches(in: selectorPart, range: partRange).compactMap { tokenMatch in
            for groupIndex in 1...3 {
                if let valueRange = Range(tokenMatch.range(at: groupIndex), in: selectorPart) { return String(selectorPart[valueRange]) }
            }
            return nil
        }
        return partTokens
    }

    // MARK: Elements the code clicks or submits

    /// A call that selects by a selector written in a string: querySelector(All),
    /// closest, and elfhub's (or kit's) find, findAll and waitFor. Its three
    /// groups are the string literal's.
    private static let selectingCallPattern = #"\.\s*(?:querySelector(?:All)?|closest|find(?:All)?|waitFor)\s*\(\s*"# + stringLiteralPattern
    /// The rest of that call (a second argument, as waitFor's time), and a
    /// parenthesis around it (`(await elfhub.waitFor('.send')).click()`) or an index.
    private static let selectingCallEndPattern = #"\s*(?:,[^()\n]*)?\)(?:\s*\))?(?:\s*\[\s*\d+\s*\])?"#
    /// A click or a submit on what comes before it: .click(), .submit(),
    /// .requestSubmit(), or a dispatched click or submit event.
    private static let clickOrSubmitPattern =
        #"\s*\??\.\s*(?:(?:click|submit|requestSubmit)\s*\(|dispatchEvent\s*\(\s*new\s+(?:Mouse|Pointer)?Event\s*\(\s*["'`](?:click|submit)["'`])"#

    private static let clickedSelectionExpression = try! NSRegularExpression(
        pattern: selectingCallPattern + selectingCallEndPattern + clickOrSubmitPattern
    )
    /// `const send = document.querySelector('.send')`: the variable is group 1, the literal groups 2–4.
    private static let selectionAssignedToAVariableExpression = try! NSRegularExpression(
        pattern: #"(?<![\w$.])([A-Za-z_$][\w$]*)\s*=(?![=>])\s*(?:await\s+)?[\w$.]*"# + selectingCallPattern
    )

    /// The selectors of the elements the code clicks or submits: in the same
    /// expression (`document.querySelector('.send').click()`), or through a
    /// variable assigned the selection somewhere in the same script and
    /// clicked or submitted somewhere in it (`const s = …('#remove'); s.click()`).
    static func clickedOrSubmittedSelectors(inPageCode pageCode: String) -> [String] {
        let wholeRange = NSRange(pageCode.startIndex..., in: pageCode)
        var clickedSelectors: [String] = clickedSelectionExpression.matches(in: pageCode, range: wholeRange).compactMap { clickedMatch in
            literalText(of: clickedMatch, firstGroupIndex: 1, in: pageCode)
        }
        for assignmentMatch in selectionAssignedToAVariableExpression.matches(in: pageCode, range: wholeRange) {
            guard let variableRange = Range(assignmentMatch.range(at: 1), in: pageCode),
                  let selectorText = literalText(of: assignmentMatch, firstGroupIndex: 2, in: pageCode) else { continue }
            let escapedVariableName = NSRegularExpression.escapedPattern(for: String(pageCode[variableRange]))
            let variableClickedPattern = #"(?<![\w$.])"# + escapedVariableName + #"(?![\w$])(?:\s*\[\s*\d+\s*\])?"# + clickOrSubmitPattern
            if pageCode.range(of: variableClickedPattern, options: .regularExpression) != nil {
                clickedSelectors.append(selectorText)
            }
        }
        return clickedSelectors
    }

    /// The class, id and test-id tokens of the element each clicked or
    /// submitted selector picks: its last compound selector, in each of its
    /// comma-separated alternatives (`#compose .send` → send).
    static func clickedOrSubmittedElementTokens(inPageCode pageCode: String) -> [String] {
        clickedOrSubmittedSelectors(inPageCode: pageCode).filter(looksLikeASelector).flatMap { selectorText -> [String] in
            selectorText.components(separatedBy: ",").flatMap { selectorAlternative -> [String] in
                let compoundSelectors = selectorAlternative.components(separatedBy: CharacterSet(charactersIn: " >+~\n\t")).filter { !$0.isEmpty }
                guard let selectedElementPart = compoundSelectors.last else { return [] }
                return classIdAndTestIdTokens(inSelectorPart: selectedElementPart)
            }
        }
    }

    /// Every phrase that names a high-impact control, folded, for reading a
    /// clicked element's name from its start.
    private static let highImpactPhrasesFolded: [String] = {
        let commitmentPhrases = WebCommitmentAction.allCases.flatMap { commitmentAction in
            commitmentAction.targetWords.filter { !commitmentAction.needsMoneyAround($0) }
        }
        return (commitmentPhrases + ["order"] + publishWords + deleteWords + accountWords).map(WebCommitmentConsent.folded)
    }()

    /// The effects a clicked or submitted element's class, id or test id
    /// names when nothing marks it as a control: only a name that starts with
    /// its job (`.send`, `#remove`, `.place-order`, `form.post-form`), since
    /// one that ends on a job word is about content (`.feed-post`, a post in
    /// the feed); ordinary phrases (`.send-code`, `.order-history`) name none.
    static func highImpactEffects(namedByAClickedElementsToken elementToken: String) -> [KitEffect] {
        let jobName = identifierWords(elementToken).filter { !controlWordsInSelectors.contains($0) }.joined(separator: " ")
        let effects = highImpactEffects(namedBy: jobName)
        guard !effects.isEmpty else { return [] }
        let foldedJobName = WebCommitmentConsent.folded(jobName)
        let nameStartsWithItsJob = highImpactPhrasesFolded.contains { foldedPhrase in
            foldedJobName == foldedPhrase || foldedJobName.hasPrefix(foldedPhrase + " ")
        }
        return nameStartsWithItsJob ? effects : []
    }

    /// An identifier's words, lowercased: kebab, snake, BEM (`__`, `--`) and
    /// camel case split ("placeOrderButton" → place, order, button).
    static func identifierWords(_ identifier: String) -> [String] {
        let camelCaseSplit = identifier.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        return camelCaseSplit
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0.lowercased() }
    }

    /// The effects a control's class, id or test id names: its words without
    /// the control words, read as a name (the first trailing run of them
    /// that names an effect, so "msg form send" reads as "send", while
    /// "order history" stays an order's history).
    static func highImpactEffects(namedBySelectorToken selectorToken: String) -> [KitEffect] {
        let jobWords = identifierWords(selectorToken).filter { !controlWordsInSelectors.contains($0) }
        for firstWordIndex in jobWords.indices {
            let effects = highImpactEffects(namedBy: jobWords[firstWordIndex...].joined(separator: " "))
            if !effects.isEmpty { return effects }
        }
        return []
    }

    /// A quoted string; its three groups are the double-, single- and back-quoted text.
    private static let stringLiteralPattern = #"(?:"((?:[^"\\\n]|\\.)*)"|'((?:[^'\\\n]|\\.)*)'|`((?:[^`\\]|\\.)*)`)"#
    private static let stringLiteralExpression = try! NSRegularExpression(pattern: stringLiteralPattern)

    /// Each quoted string's text (a template literal without its `${…}` parts).
    private static func stringLiterals(inCode code: String) -> [String] {
        let wholeRange = NSRange(code.startIndex..., in: code)
        return stringLiteralExpression.matches(in: code, range: wholeRange).compactMap { literalMatch in
            literalText(of: literalMatch, firstGroupIndex: 1, in: code)
        }
    }

    /// The text of the string literal whose three groups start at `firstGroupIndex`.
    private static func literalText(of literalMatch: NSTextCheckingResult, firstGroupIndex: Int, in code: String) -> String? {
        for groupIndex in firstGroupIndex..<(firstGroupIndex + 3) {
            guard let groupRange = Range(literalMatch.range(at: groupIndex), in: code) else { continue }
            return String(code[groupRange])
                .replacingOccurrences(of: #"\$\{[^}]*\}"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        }
        return nil
    }

    /// A CSS selector rather than words: brackets, an id, a child
    /// combinator, or a word with a class or pseudo-class in it ("div.post",
    /// ".feed-post", "li:first-child"). A dot or colon ending a word ("Send
    /// now.", "Note:") is punctuation.
    private static func looksLikeASelector(_ literalText: String) -> Bool {
        if literalText.contains(where: { "[]#>{}=".contains($0) }) { return true }
        return literalText.range(of: #"(?:^|[\w\s-])[.:][A-Za-z_-]"#, options: .regularExpression) != nil
    }

    private static let namedAttributeExpression = try! NSRegularExpression(
        pattern: #"\[\s*(?:aria-label|title|value|name|alt|data-tooltip)\s*[~|^$*]?=\s*(?:"([^"]*)"|'([^']*)'|([^\]\s]+))"#,
        options: [.caseInsensitive]
    )

    private static func namedAttributeValues(inSelector selectorText: String) -> [String] {
        let wholeRange = NSRange(selectorText.startIndex..., in: selectorText)
        return namedAttributeExpression.matches(in: selectorText, range: wholeRange).compactMap { attributeMatch in
            for groupIndex in 1...3 {
                if let valueRange = Range(attributeMatch.range(at: groupIndex), in: selectorText) { return String(selectorText[valueRange]) }
            }
            return nil
        }
    }

    private static let regularExpressionLiteralExpression = try! NSRegularExpression(
        pattern: #"(?:^|[(=,:!&|?{};\[])\s*/((?:[^/\\\n]|\\.)+)/[a-z]*"#,
        options: [.anchorsMatchLines]
    )

    /// The words of each regular expression literal's alternatives:
    /// `/^\s*send( now)?$/i` gives "send now".
    private static func regularExpressionWords(inCode code: String) -> [String] {
        let wholeRange = NSRange(code.startIndex..., in: code)
        return regularExpressionLiteralExpression.matches(in: code, range: wholeRange).flatMap { expressionMatch -> [String] in
            guard let bodyRange = Range(expressionMatch.range(at: 1), in: code) else { return [] }
            let expressionWords = String(code[bodyRange])
                .replacingOccurrences(of: #"\\[sbwdSBWD]|[\^$*+?()\[\].]"#, with: " ", options: .regularExpression)
            return expressionWords.components(separatedBy: "|")
                .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                .filter { $0.contains(where: \.isLetter) }
        }
    }

    // MARK: Scripts

    /// Commands that remove files, and those whose words carry on to another command.
    private static let fileRemovingCommandNames: Set<String> = ["rm", "rmdir", "unlink", "srm", "shred", "trash"]
    private static let mailSendingCommandNames: Set<String> = ["mail", "mailx", "sendmail", "msmtp"]
    private static let wordsBeforeTheCommand: Set<String> = [
        "if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time", "nohup", "exec", "command", "builtin", "sudo", "env", "xargs",
    ]

    private static func inferredFromScript(_ script: String, readsScreenSteps: Bool) -> [KitInferredEffect] {
        var inferredEffects: [KitInferredEffect] = []
        let scratchVariableNames = variablesHoldingATemporaryFile(inScript: script)
        for commandWords in shellCommands(inScript: script) {
            if readsScreenSteps, let actStepWords = actStepWords(commandWords) {
                inferredEffects += inferredFromScreenStep(actStepWords)
                continue
            }
            inferredEffects += inferredFromShellCommand(commandWords, scratchVariableNames: scratchVariableNames)
        }
        return inferredEffects
    }

    private static let temporaryFileAssignmentExpression = try! NSRegularExpression(
        pattern: #"(?:^|[\s;&|(])(?:local\s+|export\s+|readonly\s+)?([A-Za-z_][A-Za-z0-9_]*)="?(?:\$\(\s*|`\s*)mktemp\b"#,
        options: [.anchorsMatchLines]
    )

    /// Variables the script set from mktemp (`TMP=$(mktemp)`): the files and
    /// folders they name are the script's own to remove.
    private static func variablesHoldingATemporaryFile(inScript script: String) -> Set<String> {
        let wholeRange = NSRange(script.startIndex..., in: script)
        return Set(temporaryFileAssignmentExpression.matches(in: script, range: wholeRange).compactMap { assignmentMatch in
            Range(assignmentMatch.range(at: 1), in: script).map { String(script[$0]) }
        })
    }

    /// Programs whose heredoc is a script of their own, read as the script's commands.
    private static let shellInterpreterNames: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    /// One command's words, unquoted, from the start of the command (after
    /// `if`, `sudo`, `xargs`, `NAME=value`…). A word that held an unquoted or
    /// double-quoted `$` keeps it, so a variable reads as unknown. Lines
    /// continued with a backslash are one command; a heredoc's lines are
    /// the input of the command that opened it — one more word for it
    /// (`osascript <<EOF`), or, for a shell (`sh <<EOF`), commands of their own.
    static func shellCommands(inScript script: String) -> [[String]] {
        let (liftedScript, heredocBodies) = scriptWithHeredocsLifted(script.replacingOccurrences(of: "\\\n", with: " "))
        return wordsOfCommands(inScript: liftedScript).flatMap { commandWords -> [[String]] in
            let heredocIndexes = commandWords.compactMap(heredocIndex(ofPlaceholderWord:))
            guard !heredocIndexes.isEmpty else { return [commandWords] }
            if let firstWord = commandWords.first, shellInterpreterNames.contains(commandName(firstWord)) {
                return heredocIndexes.flatMap { shellCommands(inScript: heredocBodies[$0]) }
            }
            return [commandWords.map { word in heredocIndex(ofPlaceholderWord: word).map { heredocBodies[$0] } ?? word }]
        }
    }

    /// Stands for a heredoc's body in the lifted script (control characters no script writes).
    private static func heredocPlaceholderWord(_ heredocIndex: Int) -> String {
        "\u{1}heredoc\(heredocIndex)\u{1}"
    }

    private static func heredocIndex(ofPlaceholderWord word: String) -> Int? {
        guard word.hasPrefix("\u{1}heredoc"), word.hasSuffix("\u{1}") else { return nil }
        return Int(word.dropFirst("\u{1}heredoc".count).dropLast())
    }

    /// The script with each heredoc's `<<WORD` (also `<<-WORD`, `<<'WORD'`,
    /// `<<"WORD"`; never `<<<` or inside quotes or a comment) replaced by a
    /// placeholder word and its body lines taken out, and the bodies in order.
    private static func scriptWithHeredocsLifted(_ script: String) -> (script: String, heredocBodies: [String]) {
        let scriptLines = script.components(separatedBy: "\n")
        var liftedLines: [String] = []
        var heredocBodies: [String] = []
        var lineIndex = 0
        while lineIndex < scriptLines.count {
            let (liftedLine, openedHeredocs) = lineWithHeredocsLifted(scriptLines[lineIndex], firstHeredocIndex: heredocBodies.count)
            liftedLines.append(liftedLine)
            lineIndex += 1
            for openedHeredoc in openedHeredocs {
                var bodyLines: [String] = []
                while lineIndex < scriptLines.count {
                    let bodyLine = scriptLines[lineIndex]
                    lineIndex += 1
                    let comparedLine = openedHeredoc.stripsLeadingTabs ? String(bodyLine.drop { $0 == "\t" }) : bodyLine
                    if comparedLine == openedHeredoc.delimiter { break }
                    bodyLines.append(comparedLine)
                }
                heredocBodies.append(bodyLines.joined(separator: "\n"))
            }
        }
        return (liftedLines.joined(separator: "\n"), heredocBodies)
    }

    private static func lineWithHeredocsLifted(
        _ line: String,
        firstHeredocIndex: Int
    ) -> (line: String, openedHeredocs: [(delimiter: String, stripsLeadingTabs: Bool)]) {
        let lineCharacters = Array(line)
        var liftedLine = ""
        var openedHeredocs: [(delimiter: String, stripsLeadingTabs: Bool)] = []
        var quoteCharacter: Character?
        var characterIndex = 0
        while characterIndex < lineCharacters.count {
            let character = lineCharacters[characterIndex]
            if let openQuote = quoteCharacter {
                if character == openQuote { quoteCharacter = nil }
                liftedLine.append(character)
                characterIndex += 1
                continue
            }
            if character == "\"" || character == "'" {
                quoteCharacter = character
            } else if character == "#", characterIndex == 0 || lineCharacters[characterIndex - 1].isWhitespace {
                // The rest is a comment.
                liftedLine += String(lineCharacters[characterIndex...])
                break
            } else if character == "<", characterIndex + 1 < lineCharacters.count, lineCharacters[characterIndex + 1] == "<",
                      characterIndex == 0 || lineCharacters[characterIndex - 1] != "<",
                      characterIndex + 2 >= lineCharacters.count || lineCharacters[characterIndex + 2] != "<" {
                var delimiterIndex = characterIndex + 2
                let stripsLeadingTabs = delimiterIndex < lineCharacters.count && lineCharacters[delimiterIndex] == "-"
                if stripsLeadingTabs { delimiterIndex += 1 }
                while delimiterIndex < lineCharacters.count, lineCharacters[delimiterIndex] == " " { delimiterIndex += 1 }
                var delimiter = ""
                var delimiterQuote: Character?
                if delimiterIndex < lineCharacters.count, lineCharacters[delimiterIndex] == "'" || lineCharacters[delimiterIndex] == "\"" {
                    delimiterQuote = lineCharacters[delimiterIndex]
                    delimiterIndex += 1
                }
                while delimiterIndex < lineCharacters.count,
                      lineCharacters[delimiterIndex].isLetter || lineCharacters[delimiterIndex].isNumber || lineCharacters[delimiterIndex] == "_" {
                    delimiter.append(lineCharacters[delimiterIndex])
                    delimiterIndex += 1
                }
                if let delimiterQuote, delimiterIndex < lineCharacters.count, lineCharacters[delimiterIndex] == delimiterQuote {
                    delimiterIndex += 1
                }
                if !delimiter.isEmpty {
                    liftedLine += " " + heredocPlaceholderWord(firstHeredocIndex + openedHeredocs.count) + " "
                    openedHeredocs.append((delimiter, stripsLeadingTabs))
                    characterIndex = delimiterIndex
                    continue
                }
            }
            liftedLine.append(character)
            characterIndex += 1
        }
        return (liftedLine, openedHeredocs)
    }

    /// The tokenizer: each command's words, before any heredoc is put back.
    private static func wordsOfCommands(inScript script: String) -> [[String]] {
        var commands: [[String]] = []
        var currentWords: [String] = []
        var currentWord = ""
        var isInsideWord = false
        var quoteCharacter: Character?
        var isInsideComment = false
        var previousCharacter: Character = "\n"

        func endWord() {
            if isInsideWord { currentWords.append(currentWord) }
            currentWord = ""
            isInsideWord = false
        }
        func endCommand() {
            endWord()
            if !currentWords.isEmpty { commands.append(currentWords) }
            currentWords = []
        }

        for character in script {
            defer { previousCharacter = character }
            if isInsideComment {
                if character == "\n" { isInsideComment = false; endCommand() }
                continue
            }
            if let openQuote = quoteCharacter {
                if character == openQuote {
                    quoteCharacter = nil
                } else {
                    currentWord.append(character)
                }
                continue
            }
            switch character {
            case "\"", "'":
                quoteCharacter = character
                isInsideWord = true
            case "#" where !isInsideWord && (previousCharacter.isWhitespace || ";&|(".contains(previousCharacter)):
                isInsideComment = true
            case ";", "&", "|", "\n", "(", ")", "`":
                endCommand()
            case _ where character.isWhitespace:
                endWord()
            default:
                currentWord.append(character)
                isInsideWord = true
            }
        }
        endCommand()
        return commands.compactMap(wordsFromTheCommandOn)
    }

    /// The words from the command's own name on; nil when nothing is left.
    private static func wordsFromTheCommandOn(_ words: [String]) -> [String]? {
        var remainingWords = words[...]
        while let firstWord = remainingWords.first {
            let isVariableSetting = firstWord.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil
            let carriesOnToACommand = wordsBeforeTheCommand.contains(firstWord)
            // The options of sudo, env and xargs come before the command they start.
            let isAnOptionOfTheWordBefore = firstWord.hasPrefix("-") && remainingWords.startIndex > words.startIndex
                && ["sudo", "env", "xargs"].contains(words[remainingWords.startIndex - 1])
            guard isVariableSetting || carriesOnToACommand || isAnOptionOfTheWordBefore else { break }
            remainingWords = remainingWords.dropFirst()
        }
        return remainingWords.isEmpty ? nil : Array(remainingWords)
    }

    private static func commandName(_ commandWord: String) -> String {
        (commandWord as NSString).lastPathComponent
    }

    /// The words that aren't options (after `--`, every word).
    private static func operands(_ argumentWords: ArraySlice<String>) -> [String] {
        var operandWords: [String] = []
        var optionsHaveEnded = false
        for argumentWord in argumentWords {
            if !optionsHaveEnded && argumentWord == "--" { optionsHaveEnded = true; continue }
            if !optionsHaveEnded && argumentWord.hasPrefix("-") && argumentWord.count > 1 { continue }
            operandWords.append(argumentWord)
        }
        return operandWords
    }

    /// A path the script may clean up: a plain relative path (the script
    /// runs in a folder made for the run), one in $TMPDIR, /tmp or
    /// /private/tmp, or a file or folder it made with mktemp — never one
    /// that climbs out with "..".
    private static func isInsideTheScratchFolder(_ pathWord: String, scratchVariableNames: Set<String>) -> Bool {
        guard !pathWord.isEmpty, !pathWord.split(separator: "/").contains("..") else { return false }
        let temporaryFolderPrefixes = ["$TMPDIR", "${TMPDIR}", "/tmp/", "/private/tmp/"]
            + scratchVariableNames.flatMap { ["$\($0)", "${\($0)}"] }
        for temporaryFolderPrefix in temporaryFolderPrefixes where pathWord.hasPrefix(temporaryFolderPrefix) {
            let restOfPath = pathWord.dropFirst(temporaryFolderPrefix.count)
            // "$TMPFILE" isn't "$TMP" followed by more: only the end, or a slash after a variable, counts.
            if temporaryFolderPrefix.hasSuffix("/") || restOfPath.isEmpty || restOfPath.hasPrefix("/") { return true }
        }
        return !pathWord.hasPrefix("/") && !pathWord.hasPrefix("~") && !pathWord.hasPrefix("$")
    }

    private static func inferredFromShellCommand(_ commandWords: [String], scratchVariableNames: Set<String>) -> [KitInferredEffect] {
        guard let firstWord = commandWords.first else { return [] }
        let name = commandName(firstWord)
        let argumentWords = commandWords.dropFirst()

        if fileRemovingCommandNames.contains(name) {
            let pathWords = operands(argumentWords)
            guard pathWords.contains(where: { !isInsideTheScratchFolder($0, scratchVariableNames: scratchVariableNames) }) else { return [] }
            return [KitInferredEffect(effect: .delete, rule: .scriptRemovesFilesOutsideItsScratchFolder, evidence: name)]
        }
        if name == "find" {
            let searchRoots = Array(argumentWords.prefix { !$0.hasPrefix("-") && $0 != "(" && $0 != "!" })
            let deletesWhatItFinds = argumentWords.contains("-delete")
                || zip(argumentWords, argumentWords.dropFirst()).contains { optionWord, nextWord in
                    ["-exec", "-execdir", "-ok", "-okdir"].contains(optionWord) && fileRemovingCommandNames.contains(commandName(nextWord))
                }
            guard deletesWhatItFinds, searchRoots.isEmpty || searchRoots.contains(where: { !isInsideTheScratchFolder($0, scratchVariableNames: scratchVariableNames) }) else { return [] }
            return [KitInferredEffect(effect: .delete, rule: .scriptRemovesFilesOutsideItsScratchFolder, evidence: "find")]
        }
        if mailSendingCommandNames.contains(name) {
            return [KitInferredEffect(effect: .message, rule: .scriptSendsMail, evidence: name)]
        }
        if name == "git", subcommand(of: argumentWords, optionsTakingAValue: ["-C", "-c", "--git-dir", "--work-tree"]) == "push" {
            return [KitInferredEffect(effect: .publish, rule: .scriptPublishes, evidence: "git push")]
        }
        if ["npm", "yarn", "pnpm"].contains(name) {
            switch subcommand(of: argumentWords, optionsTakingAValue: []) {
            case "publish": return [KitInferredEffect(effect: .publish, rule: .scriptPublishes, evidence: "\(name) publish")]
            case "unpublish": return [KitInferredEffect(effect: .delete, rule: .scriptPublishes, evidence: "\(name) unpublish")]
            default: return []
            }
        }
        if name == "gh" {
            let ghWords = operands(argumentWords)
            guard ghWords.count >= 2 else { return [] }
            let ghCommand = "gh \(ghWords[0]) \(ghWords[1])"
            if ["create", "comment"].contains(ghWords[1]) { return [KitInferredEffect(effect: .publish, rule: .scriptPublishes, evidence: ghCommand)] }
            if ghWords[1] == "delete" { return [KitInferredEffect(effect: .delete, rule: .scriptPublishes, evidence: ghCommand)] }
            return []
        }
        if name == "curl" {
            let requestMethods = zip(argumentWords, argumentWords.dropFirst()).compactMap { optionWord, nextWord in
                ["-X", "--request"].contains(optionWord) ? nextWord : nil
            } + argumentWords.compactMap { argumentWord -> String? in
                if argumentWord.hasPrefix("-X"), argumentWord.count > 2 { return String(argumentWord.dropFirst(2)) }
                if argumentWord.hasPrefix("--request=") { return String(argumentWord.dropFirst("--request=".count)) }
                return nil
            }
            guard requestMethods.contains(where: { $0.uppercased() == "DELETE" }) else { return [] }
            return [KitInferredEffect(effect: .delete, rule: .scriptSendsADeleteRequest, evidence: "curl")]
        }
        if name == "osascript" {
            let appleScriptText = WebCommitmentConsent.folded(argumentWords.joined(separator: " "))
            var inferredEffects: [KitInferredEffect] = []
            for (word, effect) in [("send", KitEffect.message), ("delete", .delete), ("move to trash", .delete)]
                where containsWholeWords(word, in: appleScriptText) && !inferredEffects.contains(where: { $0.effect == effect }) {
                inferredEffects.append(KitInferredEffect(effect: effect, rule: .appleScriptSaysIt, evidence: word))
            }
            return inferredEffects
        }
        return []
    }

    /// The first word after the options (and the values of those that take one).
    private static func subcommand(of argumentWords: ArraySlice<String>, optionsTakingAValue: Set<String>) -> String? {
        var wordIndex = argumentWords.startIndex
        while wordIndex < argumentWords.endIndex {
            let argumentWord = argumentWords[wordIndex]
            if optionsTakingAValue.contains(argumentWord) {
                wordIndex += 2
                continue
            }
            if argumentWord.hasPrefix("-") {
                wordIndex += 1
                continue
            }
            return argumentWord
        }
        return nil
    }

    // MARK: Screen steps

    /// An `elfhub act` step's words from its step name on, or nil when the
    /// command isn't one: "$ELFHUB_ACT", "$KIT_ACT", `elfhub act` or the
    /// scripts' own `act` function.
    private static func actStepWords(_ commandWords: [String]) -> [String]? {
        guard let firstWord = commandWords.first else { return nil }
        if firstWord == "act" || firstWord.contains("ELFHUB_ACT") || firstWord.contains("KIT_ACT") {
            return Array(commandWords.dropFirst())
        }
        if commandName(firstWord) == "elfhub", commandWords.count > 1, commandWords[1] == "act" {
            return Array(commandWords.dropFirst(2))
        }
        return nil
    }

    /// Options of a step that name what it acts on, and those that take a value that names nothing.
    private static let actOptionsNamingTheControl: Set<String> = ["--title", "--to-title"]
    private static let actOptionsTakingOtherValues: Set<String> = [
        "--app", "--dom-id", "--role", "--window-point", "--near", "--to-dom-id", "--to-role", "--to-window-point", "--by", "--count",
        "--keys", "--prefix", "--timeout",
    ]

    private static func inferredFromScreenStep(_ stepWords: [String]) -> [KitInferredEffect] {
        guard let stepName = stepWords.first else { return [] }
        var namedTexts: [String] = []
        var positionalWords: [String] = []
        var wordIndex = 1
        while wordIndex < stepWords.count {
            let stepWord = stepWords[wordIndex]
            if actOptionsNamingTheControl.contains(stepWord), wordIndex + 1 < stepWords.count {
                namedTexts.append(stepWords[wordIndex + 1])
                wordIndex += 2
            } else if actOptionsTakingOtherValues.contains(stepWord) {
                wordIndex += 2
            } else {
                if !stepWord.hasPrefix("--") { positionalWords.append(stepWord) }
                wordIndex += 1
            }
        }
        switch stepName {
        case "click", "drag":
            break
        case "menu", "choose-menu-item":
            // A menu path given as words or "File > Move to Trash".
            namedTexts += positionalWords.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ">›")) }
        case "keys":
            let movesToTrash = positionalWords.contains { keysWord in
                let keyParts = Set(keysWord.lowercased().split(whereSeparator: { "+,-".contains($0) }).map(String.init))
                return (keyParts.contains("cmd") || keyParts.contains("command")) && (keyParts.contains("delete") || keyParts.contains("backspace"))
            }
            return movesToTrash ? [KitInferredEffect(effect: .delete, rule: .screenStepPressesMoveToTrashKeys, evidence: "⌘⌫")] : []
        default:
            // Typing, opening, waiting and reading name nothing it presses.
            return []
        }
        var inferredEffects: [KitInferredEffect] = []
        for namedText in namedTexts where !namedText.contains("$") {
            let trimmedText = namedText.trimmingCharacters(in: .whitespaces)
            for effect in highImpactEffects(namedBy: trimmedText) {
                inferredEffects.append(KitInferredEffect(effect: effect, rule: .screenStepPressesAControlNamedForIt, evidence: trimmedText))
            }
        }
        return inferredEffects
    }

    // MARK: Agent briefs

    /// Each verb with the forms a brief writes it in. A noun that shares a
    /// form is left out ("messages", "emails"), so reading them isn't sending.
    private static let briefVerbs: [(forms: [String], effect: KitEffect)] = [
        (["send", "sends", "sent", "sending"], .message),
        (["message", "messaged", "messaging"], .message),
        (["invite", "invites", "invited", "inviting"], .message),
        (["reply", "replies", "replied", "replying"], .message),
        (["email", "emailed", "emailing"], .message),
        (["post", "posts", "posted", "posting"], .publish),
        (["publish", "publishes", "published", "publishing"], .publish),
        (["tweet", "tweets", "tweeted", "tweeting"], .publish),
        (["comment", "comments", "commented", "commenting"], .publish),
        (["share", "shares", "shared", "sharing"], .publish),
        (["buy", "buys", "bought", "buying"], .purchase),
        (["pay", "pays", "paid", "paying"], .purchase),
        (["purchase", "purchases", "purchased", "purchasing"], .purchase),
        (["order", "orders", "ordered", "ordering"], .purchase),
        (["book", "books", "booked", "booking"], .purchase),
        (["subscribe", "subscribes", "subscribed", "subscribing"], .purchase),
        (["donate", "donates", "donated", "donating"], .purchase),
        (["delete", "deletes", "deleted", "deleting"], .delete),
        (["remove", "removes", "removed", "removing"], .delete),
        (["trash", "trashes", "trashed", "trashing"], .delete),
        (["erase", "erases", "erased", "erasing"], .delete),
        (["deactivate", "deactivates", "deactivated", "deactivating"], .account),
        (["change password", "changes password", "changed password", "changing password"], .account),
        (["close account", "closes account", "closed account", "closing account"], .account),
        (["delete account", "deletes account", "deleted account", "deleting account"], .account),
    ]

    /// The widest the brief's words suggest: an agent command is the screen
    /// agent doing a job by hand, so any of these verbs in its brief counts.
    private static func inferredFromBrief(_ briefText: String) -> [KitInferredEffect] {
        let foldedBrief = WebCommitmentConsent.folded(briefText)
        return briefVerbs.compactMap { briefVerb in
            briefVerb.forms.first { containsWholeWords($0, in: foldedBrief) }.map { matchedForm in
                KitInferredEffect(effect: briefVerb.effect, rule: .agentBriefSaysIt, evidence: matchedForm)
            }
        }
    }
}
