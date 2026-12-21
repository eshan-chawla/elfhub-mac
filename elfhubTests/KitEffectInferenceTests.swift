//
//  KitEffectInferenceTests.swift
//  elfhubTests
//
//  What elfhub reads a kit command's effects to be (KitEffectInference):
//  its own reading of the code, never only the kit's word — a page command
//  that presses a control named Send, a script that removes files outside
//  its scratch folder, a screen step that presses Move to Trash — beside
//  the effects a Kit Spec command declares. Only publish, message,
//  purchase, delete and account are high-impact (they ask every run), and
//  Settings › Kits says each command's effects in plain words.
//

import Foundation
import Testing
@testable import elfhub

struct KitEffectInferenceTests {

    private static func command(
        kind: KitCommandKind,
        description: String = "does a job",
        body: String = "",
        declaredEffects: [KitEffect] = [],
        isKitSpec: Bool = false
    ) -> KitCommand {
        var command = KitCommand(
            slug: "job", name: "Job", description: description, kind: kind, inputs: [], outputs: "", doneWhen: "",
            timeoutInSeconds: 60, body: body
        )
        if isKitSpec {
            command.format = .kitSpec(version: "0.1")
            command.effects = declaredEffects
        }
        return command
    }

    private static func inferred(_ kind: KitCommandKind, code: String) -> [KitEffect] {
        KitEffectInference.effects(of: command(kind: kind), code: code).inferred.map(\.effect)
    }

    // MARK: Page code

    @Test func pageCodeThatPressesAControlNamedForAHighImpactEffectHasIt() {
        let sendCode = #"""
        const button = kit.find('button[aria-label="Send now"]');
        button.click();
        return { sent: true };
        """#
        #expect(Self.inferred(.page, code: sendCode) == [.message])
        let deleteCode = #"""
        for (const item of kit.findAll('li')) {
          const remove = [...item.querySelectorAll('button')].find((b) => kit.text(b) === 'Delete conversation');
          remove.click();
        }
        """#
        #expect(Self.inferred(.page, code: deleteCode) == [.delete])
        #expect(Self.inferred(.page, code: #"kit.find('button[title="Place order"]').click();"#) == [.purchase])
        #expect(Self.inferred(.page, code: #"const post = [...document.querySelectorAll('button')].find(b => b.textContent.trim() === "Post"); post.click();"#) == [.publish])
        #expect(Self.inferred(.page, code: #"if (/^\s*deactivate account\s*$/i.test(kit.text(b))) b.click();"#).contains(.account))
    }

    @Test func pageCodeThatOnlyReadsOrPressesSomethingHarmlessHasNoHighImpactEffect() {
        // Names Send, but presses nothing: it only reads.
        #expect(Self.inferred(.page, code: #"return kit.findAll('[aria-label="Send"]').length;"#).isEmpty)
        #expect(Self.inferred(.page, code: #"kit.find('button[aria-label="Show more results"]').click(); return kit.findAll('li').map(kit.text);"#).isEmpty)
        // An order's history is no order.
        #expect(Self.inferred(.page, code: #"kit.find('a[aria-label="Order history"]').click();"#).isEmpty)
        // A class name is code, not a control's name.
        #expect(Self.inferred(.page, code: #"kit.find('div.post-card .feed-post').click();"#).isEmpty)
    }

    @Test func theRuleThatFoundAnEffectIsRecordedAndExplained() throws {
        let effects = KitEffectInference.effects(
            of: Self.command(kind: .page),
            code: #"kit.find('button[aria-label="Send"]').click();"#
        )
        let inferredEffect = try #require(effects.inferred.first)
        #expect(inferredEffect.rule == .pageCodePressesAControlNamedForIt)
        #expect(inferredEffect.evidence == "Send")
        #expect(inferredEffect.explanation == "its page code presses “Send”")
    }

    @Test func aSelectorNamingTheControlByClassIdOrTestIdIsReadWordByWord() {
        // BEM, kebab, snake and camel case split into words: a control named for its job.
        #expect(Self.inferred(.page, code: "kit.find('.msg-form__send-button').click();") == [.message])
        #expect(Self.inferred(.page, code: "document.querySelector('#delete-btn').click();") == [.delete])
        #expect(Self.inferred(.page, code: #"kit.find('[data-testid="tweetButton"]').click();"#) == [.publish])
        #expect(Self.inferred(.page, code: "kit.find('button.placeOrderButton').click();") == [.purchase])
        #expect(Self.inferred(.page, code: "kit.find('.comment_box--post_btn').click();") == [.publish])
        // The element itself is a button: its class or id names the job even without "button" in it.
        #expect(Self.inferred(.page, code: "kit.find('button#remove').click();") == [.delete])
        // Classes about content, on something that isn't a control, name no job.
        #expect(Self.inferred(.page, code: "kit.find('div.post-card .feed-post').click();").isEmpty)
        #expect(Self.inferred(.page, code: "kit.find('.order-history-button').click();").isEmpty)
    }

    @Test func anElementTheCodeClicksOrSubmitsIsNamedByItsSelectorEvenWithoutAControlMarker() {
        // Clicked or submitted in the same expression.
        #expect(Self.inferred(.page, code: "document.querySelector('.send').click();") == [.message])
        #expect(Self.inferred(.page, code: "document.querySelector('form.post-form').requestSubmit();") == [.publish])
        #expect(Self.inferred(.page, code: "(await elfhub.waitFor('#compose .send')).click();") == [.message])
        #expect(Self.inferred(.page, code: "document.querySelectorAll('.delete-row')[0].click();") == [.delete])
        // Through a variable assigned from the selection in the same script.
        #expect(Self.inferred(.page, code: "const s = document.querySelector('#remove'); s.click();") == [.delete])
        #expect(Self.inferred(.page, code: "let composer = elfhub.find(\"form#share-update\");\ncomposer.submit();") == [.publish])
        #expect(Self.inferred(.page, code: "const target = await elfhub.waitFor('.place-order');\ntarget.dispatchEvent(new MouseEvent('click', { bubbles: true }));") == [.purchase])
        // A name that only ends on a job word is about content ("a post in the feed"), and ordinary phrases stay ordinary.
        #expect(Self.inferred(.page, code: "kit.find('div.post-card .feed-post').click();").isEmpty)
        #expect(Self.inferred(.page, code: "document.querySelector('.send-code').click();").isEmpty)
        #expect(Self.inferred(.page, code: "document.querySelector('.order-history').click();").isEmpty)
        // Selected but only read, while something harmless is clicked.
        #expect(Self.inferred(.page, code: """
            const card = document.querySelector('div.post-card');
            const sendBox = document.querySelector('.send');
            document.querySelector('.show-more').click();
            return [card.textContent, sendBox.textContent];
            """).isEmpty)
    }

    // MARK: Terminal

    @Test func aScriptThatRemovesFilesOutsideItsScratchFolderDeletes() {
        #expect(Self.inferred(.terminal, code: "rm -rf \"$KIT_INPUT_FOLDER\"\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "cd /tmp && rm ~/Desktop/notes.txt\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "find ~/Downloads -name '*.dmg' -delete\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "find \"$HOME/Library/Caches\" -type f -exec rm {} \\;\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "trash ~/Desktop/old\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "ls | xargs rm -f /var/tmp/x\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "curl -s -X DELETE \"https://api.example.com/items/$KIT_INPUT_ID\"\n") == [.delete])
    }

    @Test func aScriptThatSendsMailOrPublishesHasThoseEffects() {
        #expect(Self.inferred(.terminal, code: "mail -s \"$KIT_INPUT_SUBJECT\" someone@example.com < body.txt\n") == [.message])
        #expect(Self.inferred(.terminal, code: "git -C \"$KIT_INPUT_REPO\" push origin main\n") == [.publish])
        #expect(Self.inferred(.terminal, code: "npm publish --access public\n") == [.publish])
        #expect(Self.inferred(.terminal, code: "gh issue comment 12 --body \"$KIT_INPUT_TEXT\"\n") == [.publish])
        #expect(Self.inferred(.terminal, code: "osascript -e 'tell application \"Mail\" to send (first outgoing message)'\n") == [.message])
    }

    @Test func continuedLinesAndHeredocsAreReadAsTheCommandsTheyAre() {
        #expect(Self.inferred(.terminal, code: "rm -rf \\\n  \"$HOME/x\"\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "git \\\n  push origin main\n") == [.publish])
        #expect(Self.inferred(.terminal, code: "osascript <<EOF\ntell application \"Mail\"\n  send (first outgoing message)\nend tell\nEOF\necho done\n") == [.message])
        #expect(Self.inferred(.terminal, code: "osascript <<'APPLESCRIPT'\ntell application \"Finder\" to delete file \"x\"\nAPPLESCRIPT\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "/bin/sh <<-END\n\trm -rf ~/Documents/old\n\tEND\n") == [.delete])
        // A heredoc's lines are the input, never commands of the script itself.
        #expect(Self.inferred(.terminal, code: "cat <<EOF\nrm -rf ~\ngit push\nEOF\n").isEmpty)
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" click --app com.apple.mail \\\n  --role AXButton \\\n  --title \"Send\"\n") == [.message])
    }

    @Test func filesTheScriptMadeForItselfAreItsToRemove() {
        #expect(Self.inferred(.terminal, code: "TMP=$(mktemp)\necho hi > \"$TMP\"\nrm -f \"$TMP\"\n").isEmpty)
        #expect(Self.inferred(.terminal, code: "WORK=`mktemp -d`\nrm -rf \"${WORK}/parts\"\n").isEmpty)
        #expect(Self.inferred(.terminal, code: "rm -f /tmp/elfhub-x.txt\nrm -rf /private/tmp/elfhub-y\nrm -f \"$TMPDIR/z\"\n").isEmpty)
        // Another variable, or climbing out of /tmp, is still a delete.
        #expect(Self.inferred(.terminal, code: "TMP=$(mktemp)\nrm -f \"$OTHER\"\n") == [.delete])
        #expect(Self.inferred(.terminal, code: "rm -rf /tmp/../Users/me\n") == [.delete])
    }

    @Test func aScriptWhoseWordsOnlyMentionSuchThingsHasNone() {
        // Its own scratch folder (the run's working folder) and $TMPDIR are its to clean.
        #expect(Self.inferred(.terminal, code: "rm -f out.txt\nrm -rf \"$TMPDIR/elfhub-x\"\n").isEmpty)
        // An argument, a comment or a search, never a command that removes or sends.
        #expect(Self.inferred(.terminal, code: "echo \"rm -rf /\"\n# rm -rf ~\ngrep -r send .\n").isEmpty)
        #expect(Self.inferred(.terminal, code: "git status\ngit log --oneline\n").isEmpty)
        #expect(Self.inferred(.terminal, code: "curl -s https://api.example.com/items\n").isEmpty)
    }

    // MARK: Screen steps

    @Test func aScreenStepThatPressesSuchAControlHasItsEffect() {
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" click --app com.apple.mail --role AXButton --title \"Send\" || exit 1\n") == [.message])
        #expect(Self.inferred(.screen, code: "act() { \"$ELFHUB_ACT\" \"$@\"; }\nact click --app com.apple.finder --role AXMenuItem --title \"Move to Trash\"\n") == [.delete])
        #expect(Self.inferred(.screen, code: "\"$KIT_ACT\" keys --app com.apple.finder cmd+delete\n") == [.delete])
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" drag --app com.apple.finder --role AXImage --title \"Report\" --to-title \"Trash\"\n") == [.delete])
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" menu --app com.apple.finder \"File\" \"Move to Trash\"\n") == [.delete])
    }

    @Test func screenStepsThatTypeOrPressHarmlessControlsHaveNoHighImpactEffect() {
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" click --app com.google.Chrome --dom-id loadUnpacked\n").isEmpty)
        // Typed words are the user's text, not a control it presses.
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" type --app com.apple.TextEdit \"Delete everything and send it\"\n").isEmpty)
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" menu --app com.apple.TextEdit \"Format\" \"Font\" \"Bold\"\n").isEmpty)
        #expect(Self.inferred(.screen, code: "\"$ELFHUB_ACT\" keys --app com.apple.TextEdit cmd+a\n").isEmpty)
    }

    // MARK: Agent briefs

    @Test func anAgentCommandsBriefSaysWhatItDoes() {
        let sendingBrief = Self.command(kind: .agent, description: "Invite someone", body: "Send a connection request to {name}.")
        #expect(KitEffectInference.effects(of: sendingBrief, code: nil).inferred.map(\.effect) == [.message])
        let readingBrief = Self.command(kind: .agent, description: "Reads the inbox", body: "Open Mail and read the newest messages.")
        #expect(KitEffectInference.effects(of: readingBrief, code: nil).inferred.isEmpty)
    }

    @Test func anAgentBriefsVerbsCountInEveryForm() {
        func briefEffects(_ briefText: String) -> [KitEffect] {
            KitEffectInference.effects(of: Self.command(kind: .agent, description: "", body: briefText), code: nil).inferred.map(\.effect)
        }
        #expect(briefEffects("Sends a connection request to {name}.") == [.message])
        #expect(briefEffects("Replies to the newest thread.") == [.message])
        #expect(briefEffects("Posts the draft to the team page.") == [.publish])
        #expect(briefEffects("Deletes old drafts and removes empty folders.") == [.delete])
        #expect(briefEffects("Buys the ticket once it's booked.") == [.purchase])
        #expect(briefEffects("Paying the invoice.") == [.purchase])
        #expect(briefEffects("Publishes the release notes.") == [.publish])
        // A noun isn't the verb: reading messages and emails sends nothing.
        #expect(briefEffects("Summarize the unread messages and emails.").isEmpty)
    }

    // MARK: Declared and inferred

    @Test func aKitSpecCommandsEffectsAreWhatItDeclaresAndWhatElfhubFinds() {
        let declaredReading = Self.command(kind: .page, declaredEffects: [.read, .navigate], isKitSpec: true)
        let effects = KitEffectInference.effects(of: declaredReading, code: #"kit.find('button[aria-label="Send"]').click();"#)
        #expect(effects.declared == [.read, .navigate])
        #expect(effects.all == [.read, .navigate, .message])
        #expect(effects.highImpact == [.message])

        // A declared high-impact effect counts even when the code can't show it (selectors built at run time).
        let declaredSending = Self.command(kind: .page, declaredEffects: [.fill, .message], isKitSpec: true)
        let declaredEffects = KitEffectInference.effects(of: declaredSending, code: "kit.find(kit.inputs.selector).click();")
        #expect(declaredEffects.inferred.isEmpty)
        #expect(declaredEffects.highImpact == [.message])

        // A format-1 command declares nothing: what elfhub finds is all there is.
        let formatOne = Self.command(kind: .page)
        #expect(KitEffectInference.effects(of: formatOne, code: #"kit.find('button[aria-label="Send"]').click();"#).declared.isEmpty)
        #expect(KitEffectInference.effects(of: formatOne, code: #"kit.find('button[aria-label="Send"]').click();"#).highImpact == [.message])
    }

    @Test func onlyPublishMessagePurchaseDeleteAndAccountAreHighImpact() {
        #expect(KitEffect.allCases.filter(\.isHighImpact) == [.publish, .message, .purchase, .delete, .account])
        let submitting = Self.command(kind: .page, declaredEffects: [.fill, .submit, .upload, .download], isKitSpec: true)
        #expect(KitEffectInference.effects(of: submitting, code: "return 1;").highImpact.isEmpty)
    }

    @Test func elfhubsOwnAndTheSpecsExampleKitsHaveNoHighImpactEffects() {
        for (relativePath, fileText) in BuiltInKits.chrome.files where relativePath.hasSuffix(KitCommand.scriptFileName) {
            #expect(Self.inferred(.screen, code: fileText).isEmpty, "\(relativePath)")
        }
        for (relativePath, fileText) in KitSpecFixtures.linkedInExampleFiles.merging(KitSpecFixtures.minimalKitFiles, uniquingKeysWith: { first, _ in first })
            where relativePath.hasSuffix(KitCommand.pageScriptFileName) {
            #expect(Self.inferred(.page, code: fileText).isEmpty, "\(relativePath)")
        }
    }

    // MARK: Settings › Kits

    @Test func settingsSaysACommandsEffectsInPlainWordsWithTheHighImpactOnesFirst() {
        let sending = KitEffectInference.effects(
            of: Self.command(kind: .page, declaredEffects: [.read, .navigate], isKitSpec: true),
            code: #"kit.find('button[aria-label="Send"]').click();"#
        )
        #expect(KitSettingsText.effectsLine(sending) == "Asks you each run: it sends messages. It also reads and opens pages.")
        #expect(KitSettingsText.effectsHelpText(sending) == "Its files say it reads and opens pages.\nelfhub found: its page code presses “Send”.")

        let reading = KitEffectInference.effects(of: Self.command(kind: .page, declaredEffects: [.read], isKitSpec: true), code: "return 1;")
        #expect(KitSettingsText.effectsLine(reading) == "It reads.")

        let unknown = KitEffectInference.effects(of: Self.command(kind: .terminal), code: "echo hi\n")
        #expect(KitSettingsText.effectsLine(unknown) == nil)
    }
}
