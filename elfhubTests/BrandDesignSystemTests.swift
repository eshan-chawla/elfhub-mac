//
//  BrandDesignSystemTests.swift
//  elfhubTests
//
//  The brand foundations: colors follow the view's appearance with the
//  brand guide's light and dark values, the interface is set in the
//  system font (SF Pro) while the bundled Fraunces and JetBrains Mono load,
//  and Elf avatars get stable fills and sensible initials.
//

import AppKit
import CoreText
import Foundation
import SwiftUI
import Testing
@testable import elfhub

@MainActor
struct BrandDesignSystemTests {

    // MARK: - Colors

    private func resolvedHex(_ color: Color, colorScheme: ColorScheme) -> String {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let resolvedColor = color.resolve(in: environment)
        let red = Int((resolvedColor.red * 255).rounded())
        let green = Int((resolvedColor.green * 255).rounded())
        let blue = Int((resolvedColor.blue * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    @Test func colorRolesResolveToTheBrandValuesInLightAndDark() {
        // Cool slate neutrals, Igloo Blue as the accent and night as the igloo's doorway;
        // status colors and the Elf's orange pen keep their meaning.
        let expectedRoleValues: [(String, Color, String, String)] = [
            ("background", DS.Colors.background, "#F7F8FB", "#0E131A"),
            ("surface1", DS.Colors.surface1, "#FFFFFF", "#161C24"),
            ("surface2", DS.Colors.surface2, "#F1F4F9", "#1C2430"),
            ("borderSubtle", DS.Colors.borderSubtle, "#E2E8F0", "#273140"),
            ("borderStrong", DS.Colors.borderStrong, "#CBD5E1", "#34404F"),
            ("textPrimary", DS.Colors.textPrimary, "#0F172A", "#E6EBF2"),
            ("textSecondary", DS.Colors.textSecondary, "#4B5A6E", "#A6B2C2"),
            ("textTertiary", DS.Colors.textTertiary, "#5B6B80", "#8593A6"),
            ("textOnAccent", DS.Colors.textOnAccent, "#FFFFFF", "#FFFFFF"),
            ("accent", DS.Colors.accent, "#0D66DA", "#0D66DA"),
            ("accentHover", DS.Colors.accentHover, "#0C53C9", "#0C53C9"),
            ("accentText", DS.Colors.accentText, "#0D66DA", "#4C90EA"),
            ("accentTextHover", DS.Colors.accentTextHover, "#0C53C9", "#84B4F3"),
            ("accentSubtle", DS.Colors.accentSubtle, "#EEF5FE", "#0A1D45"),
            ("accentSubtleText", DS.Colors.accentSubtleText, "#0A3F9A", "#B5D2F9"),
            ("accentOnDark", DS.Colors.accentOnDark, "#84B4F3", "#84B4F3"),
            ("focusRing", DS.Colors.focusRing, "#1F74E3", "#84B4F3"),
            ("focusRingOnColor", DS.Colors.focusRingOnColor, "#FFFFFF", "#FFFFFF"),
            ("night", DS.Colors.night, "#1F1E4A", "#1F1E4A"),
            ("textOnNight", DS.Colors.textOnNight, "#FFFFFF", "#FFFFFF"),
            ("contrastTint", DS.Colors.contrastTint, "#0F172A", "#FFFFFF"),
            ("successBorder", DS.Colors.successBorder, "#BBF7D0", "#14532D"),
            ("warningBorder", DS.Colors.warningBorder, "#FDE68A", "#713F12"),
            ("destructiveBorder", DS.Colors.destructiveBorder, "#FECACA", "#7F1D1D"),
            ("elfPenLabel", DS.Colors.elfPenLabel, "#C2410C", "#C2410C"),
            ("welcomeGroundTop", DS.Colors.welcomeGroundTop, "#0D66DA", "#0D66DA"),
            ("welcomeGroundBottom", DS.Colors.welcomeGroundBottom, "#0C53C9", "#0C53C9"),
            ("overlayNoteSurface", DS.Colors.overlayNoteSurface, "#FFFFFF", "#FFFFFF"),
            ("overlayNoteText", DS.Colors.overlayNoteText, "#0F172A", "#0F172A"),
            ("personAvatarFill", DS.Colors.personAvatarFill, "#1E293B", "#334155"),
            ("annotate", DS.Colors.annotate, "#EA580C", "#FB923C"),
            ("success", DS.Colors.success, "#15803D", "#4ADE80"),
            ("warning", DS.Colors.warning, "#B45309", "#FBBF24"),
            ("danger", DS.Colors.destructiveText, "#B91C1C", "#F87171"),
        ]
        for (roleName, color, lightHex, darkHex) in expectedRoleValues {
            #expect(resolvedHex(color, colorScheme: .light) == lightHex, "\(roleName) in light")
            #expect(resolvedHex(color, colorScheme: .dark) == darkHex, "\(roleName) in dark")
        }

        // Fills stay the same blue in dark; blue as text gets lighter.
        #expect(resolvedHex(DS.Colors.accent, colorScheme: .dark) == "#0D66DA")
        #expect(resolvedHex(DS.Colors.accentText, colorScheme: .dark) == "#4C90EA")
        #expect(resolvedHex(DS.Colors.controlTint, colorScheme: .dark) == "#0D66DA")
    }

    /// The tokens the brand gives as an opacity of another colour: the colour underneath and how much of it shows.
    @Test func washesAndNightTextAreTheBrandsColorAtTheBrandsOpacity() {
        func resolvedOpacity(_ color: Color, colorScheme: ColorScheme) -> Float {
            var environment = EnvironmentValues()
            environment.colorScheme = colorScheme
            return color.resolve(in: environment).opacity
        }

        let expectedOpacityValues: [(String, Color, String, String, Float)] = [
            ("hoverWash", DS.Colors.hoverWash, "#0F172A", "#FFFFFF", 0.06),
            ("pressedWash", DS.Colors.pressedWash, "#0F172A", "#FFFFFF", 0.10),
            ("textOnNightMuted", DS.Colors.textOnNightMuted, "#FFFFFF", "#FFFFFF", 0.6),
            ("hairlineOnNight", DS.Colors.hairlineOnNight, "#FFFFFF", "#FFFFFF", 0.14),
            ("keycapFillOnNight", DS.Colors.keycapFillOnNight, "#FFFFFF", "#FFFFFF", 0.14),
        ]
        for (tokenName, color, lightHex, darkHex, expectedOpacity) in expectedOpacityValues {
            #expect(resolvedHex(color, colorScheme: .light) == lightHex, "\(tokenName) in light")
            #expect(resolvedHex(color, colorScheme: .dark) == darkHex, "\(tokenName) in dark")
            #expect(abs(resolvedOpacity(color, colorScheme: .light) - expectedOpacity) < 0.001, "\(tokenName) opacity in light")
            #expect(abs(resolvedOpacity(color, colorScheme: .dark) - expectedOpacity) < 0.001, "\(tokenName) opacity in dark")
        }
    }

    /// The sidebar has no colors of its own: it is the quiet panel with the selected and hover looks of the rest of the app.
    @Test func theSidebarUsesTheSharedSurfaceSelectionAndHoverColors() {
        let expectedAliases: [(String, Color, Color)] = [
            ("sidebar", DS.Colors.sidebar, DS.Colors.surface2),
            ("sidebarSelected", DS.Colors.sidebarSelected, DS.Colors.accentSubtle),
            ("sidebarText", DS.Colors.sidebarText, DS.Colors.textPrimary),
            ("sidebarTextMuted", DS.Colors.sidebarTextMuted, DS.Colors.textSecondary),
            ("sidebarHover", DS.Colors.sidebarHover, DS.Colors.hoverWash),
            ("controlTint", DS.Colors.controlTint, DS.Colors.accent),
        ]
        for (tokenName, sidebarColor, sharedColor) in expectedAliases {
            #expect(resolvedHex(sidebarColor, colorScheme: .light) == resolvedHex(sharedColor, colorScheme: .light), "\(tokenName) in light")
            #expect(resolvedHex(sidebarColor, colorScheme: .dark) == resolvedHex(sharedColor, colorScheme: .dark), "\(tokenName) in dark")
        }
    }

    @Test func aSelectedSidebarRowIsSoftBlueWithABlueIcon() {
        #expect(SidebarRowState.selected.labelColor == DS.Colors.accentSubtleText)
        #expect(SidebarRowState.selected.iconColor == DS.Colors.accentText)
        #expect(SidebarRowState.hovered.labelColor == DS.Colors.sidebarText)
        #expect(SidebarRowState.resting.iconColor == DS.Colors.sidebarTextMuted)
    }

    @Test func aSidebarRowFillsClearAtRestWashOnHoverAndSoftBlueWhenSelected() {
        #expect(SidebarRowState.resting.fillColor == Color.clear)
        #expect(SidebarRowState.hovered.fillColor == DS.Colors.sidebarHover)
        #expect(SidebarRowState.selected.fillColor == DS.Colors.sidebarSelected)
    }

    @Test func aSelectedSidebarRowStaysSelectedWhileThePointerIsOverIt() {
        #expect(SidebarRowState(isSelected: true, isHovered: true) == .selected)
        #expect(SidebarRowState(isSelected: true, isHovered: false) == .selected)
        #expect(SidebarRowState(isSelected: false, isHovered: true) == .hovered)
        #expect(SidebarRowState(isSelected: false, isHovered: false) == .resting)
    }

    /// The footer's Settings row while Settings is open: the area is marked, but the one selected row is the page inside it.
    @Test func theFooterRowOfTheOpenAreaIsStrongTextWithNoFillAndNoBlue() {
        #expect(SidebarRowState.currentArea.labelColor == DS.Colors.sidebarText)
        #expect(SidebarRowState.currentArea.iconColor == DS.Colors.sidebarText)
        #expect(SidebarRowState.currentArea.fillColor == Color.clear)
        #expect(SidebarRowState.currentArea.labelColor != SidebarRowState.selected.labelColor)
        #expect(SidebarRowState.currentArea.iconColor != SidebarRowState.selected.iconColor)
    }

    @Test func theRowOfTheOpenAreaTakesTheHoverWashButNeverBeatsTheSelectedRow() {
        #expect(SidebarRowState(isSelected: false, isCurrentArea: true, isHovered: false) == .currentArea)
        #expect(SidebarRowState(isSelected: false, isCurrentArea: true, isHovered: true) == .hovered)
        #expect(SidebarRowState(isSelected: true, isCurrentArea: true, isHovered: false) == .selected)
        #expect(SidebarRowState(isSelected: false, isCurrentArea: false, isHovered: false) == .resting)
    }

    /// The usage chart's four provider colours and "Other", as validated with the dataviz palette validator on the card
    /// surfaces (#FFFFFF light, #161C24 dark).
    @Test func chartSeriesColorsAreTheValidatedPalette() {
        let expected: [(Color, String, String)] = [
            (DS.Colors.chartSeries1, "#257DE0", "#338CED"), (DS.Colors.chartSeries2, "#00B894", "#00A888"),
            (DS.Colors.chartSeries3, "#6A4CE2", "#9887EF"), (DS.Colors.chartSeries4, "#EE7FAC", "#E24D8B"),
            (DS.Colors.chartSeriesOther, "#94A3B8", "#64748B"),
        ]
        for (color, lightHex, darkHex) in expected {
            #expect(resolvedHex(color, colorScheme: .light) == lightHex)
            #expect(resolvedHex(color, colorScheme: .dark) == darkHex)
        }
    }

    @Test func thereAreSixElfAvatarFillsInTheBrandsOrder() {
        #expect(DS.Colors.elfAvatarFills.count == ElfAvatarAppearance.fillCount)
        let expectedFillHexValues = ["#0A3F9A", "#0F766E", "#6D5BD0", "#9A6B1F", "#B4505A", "#1F1E4A"]
        for (fillIndex, expectedHex) in expectedFillHexValues.enumerated() {
            #expect(resolvedHex(DS.Colors.elfAvatarFills[fillIndex], colorScheme: .light) == expectedHex, "fill \(fillIndex) in light")
            #expect(resolvedHex(DS.Colors.elfAvatarFills[fillIndex], colorScheme: .dark) == expectedHex, "fill \(fillIndex) in dark")
        }
    }

    // MARK: - Fonts

    @Test func theBundledBrandFontsLoad() {
        BrandFonts.registerBundledFontsIfNeeded()
        for postScriptName in ["JetBrainsMono-Regular", "JetBrainsMono-Medium"] {
            let font = NSFont(name: postScriptName, size: 14)
            #expect(font?.fontName == postScriptName, "\(postScriptName) is bundled and registered")
        }
    }

    @Test func frauncesIsSetSoftAtWeight430() throws {
        BrandFonts.registerBundledFontsIfNeeded()
        let frauncesFont = try #require(BrandFonts.frauncesDisplayFont(size: 34))
        #expect(CTFontCopyFamilyName(frauncesFont) as String == "Fraunces")
        let variation = try #require(CTFontCopyVariation(frauncesFont) as? [Int: CGFloat])
        let weightAxisIdentifier = 0x77676874
        let softnessAxisIdentifier = 0x534F4654
        let wonkyAxisIdentifier = 0x574F4E4B
        #expect(variation[weightAxisIdentifier] == 430)
        #expect(variation[softnessAxisIdentifier] == 100)
        #expect((variation[wonkyAxisIdentifier] ?? 0) == 0)
        #expect(BrandFonts.frauncesDisplayWeight == 430)
        #expect(BrandFonts.frauncesDisplaySoftness == 100)
    }

    @Test func displayHeadingsAreTightAndOnTheScale() {
        for size in [24.0, 30.0, 40.0] as [CGFloat] {
            #expect(abs(DS.Typography.frauncesTracking(size: size) - size * -0.03) < 0.0001)
        }
        #expect(DS.Typography.DisplaySize.welcome == 40)
        #expect(DS.Typography.DisplaySize.mainViewTitle == 30)
        #expect(DS.Typography.DisplaySize.emptyState == 24)
    }

    /// Fraunces draws Latin only: Spanish keeps it, Hindi (Devanagari) and other scripts set display headings in
    /// the interface font.
    @Test func displayHeadingsUseFrauncesOnlyForLatinScriptLanguages() throws {
        for latinLanguage in ["en", "es", "es-MX", "pt-BR", "de", "vi", "sr-Latn"] {
            #expect(DS.Typography.displayHeadingsUseFraunces(forLanguageIdentifier: latinLanguage), "\(latinLanguage)")
        }
        for otherScriptLanguage in ["hi", "mr", "ru", "ja", "zh-Hans", "ar", "he", "bn", "sr"] {
            #expect(!DS.Typography.displayHeadingsUseFraunces(forLanguageIdentifier: otherScriptLanguage), "\(otherScriptLanguage)")
        }
        // The reason: Fraunces has the Spanish letters and no Devanagari.
        BrandFonts.registerBundledFontsIfNeeded()
        let frauncesFont = try #require(BrandFonts.frauncesDisplayFont(size: 30))
        let frauncesCharacters = CTFontCopyCharacterSet(frauncesFont) as CharacterSet
        #expect("ñáéíóúü¿¡".unicodeScalars.allSatisfy { frauncesCharacters.contains($0) })
        #expect(!"सेटिंग्स".unicodeScalars.contains { frauncesCharacters.contains($0) })
    }

    // MARK: - Motion

    @Test func aPressScalesOnlyWhenMotionIsAllowed() {
        #expect(DS.Motion.pressScale(isPressed: true, reduceMotion: false) == 0.98)
        #expect(DS.Motion.pressScale(isPressed: true, reduceMotion: true) == 1)
        #expect(DS.Motion.pressScale(isPressed: false, reduceMotion: false) == 1)
    }

    // MARK: - Buttons

    @Test func buttonsOnBlueOrNightTakeTheWhiteFocusRing() {
        #expect(DSButtonKind.inverted.focusRingColor == DS.Colors.focusRingOnColor)
        #expect(DSButtonKind.invertedOutline.focusRingColor == DS.Colors.focusRingOnColor)
        #expect(DSButtonKind.primary.focusRingColor == DS.Colors.focusRing)
    }

    // MARK: - Fields, badges, tooltips and keycaps

    @Test func aFieldIsThirtyTwoPointsTallAndThirtyEightWhenProminent() {
        #expect(DSFieldChrome.height(isProminent: false) == 32)
        #expect(DSFieldChrome.height(isProminent: true) == 38)
    }

    @Test func aFieldsBorderIsRedWithAnErrorBlueWhenFocusedAndStrongOtherwise() {
        #expect(DSFieldChrome.borderColor(isFocused: false, hasError: false) == DS.Colors.borderStrong)
        #expect(DSFieldChrome.borderColor(isFocused: true, hasError: false) == DS.Colors.accentText)
        #expect(DSFieldChrome.borderColor(isFocused: false, hasError: true) == DS.Colors.destructiveText)
        // An error stays red while the field is being typed into.
        #expect(DSFieldChrome.borderColor(isFocused: true, hasError: true) == DS.Colors.destructiveText)
    }

    @Test func aFocusedFieldHasARingInItsBordersColourAtAQuarterStrengthAndAnUnfocusedOneHasNone() throws {
        #expect(DSFieldChrome.focusRingColor(isFocused: false, hasError: false) == nil)
        #expect(DSFieldChrome.focusRingColor(isFocused: false, hasError: true) == nil)

        func resolvedOpacity(_ color: Color, colorScheme: ColorScheme) -> Float {
            var environment = EnvironmentValues()
            environment.colorScheme = colorScheme
            return color.resolve(in: environment).opacity
        }
        let blueRingColor = try #require(DSFieldChrome.focusRingColor(isFocused: true, hasError: false))
        let redRingColor = try #require(DSFieldChrome.focusRingColor(isFocused: true, hasError: true))
        for colorScheme in [ColorScheme.light, .dark] {
            #expect(resolvedHex(blueRingColor, colorScheme: colorScheme) == resolvedHex(DS.Colors.accentText, colorScheme: colorScheme))
            #expect(resolvedHex(redRingColor, colorScheme: colorScheme) == resolvedHex(DS.Colors.destructiveText, colorScheme: colorScheme))
            #expect(abs(resolvedOpacity(blueRingColor, colorScheme: colorScheme) - 0.25) < 0.001)
            #expect(abs(resolvedOpacity(redRingColor, colorScheme: colorScheme) - 0.25) < 0.001)
        }
    }

    /// A field with its own focus state, as `ElfCommittingTextField` and the add-model search box have.
    private struct FieldWithItsOwnFocusState: View {
        @FocusState private var isFocused: Bool

        var body: some View {
            TextField("", text: .constant(""))
                .dsFieldChrome(focusState: $isFocused)
        }
    }

    @Test func aSingleLineFieldKeepsItsHeightWithOrWithoutAFocusStateOfItsOwn() {
        let fieldWidth: CGFloat = 300
        let plainFieldHeight = NSHostingView(
            rootView: TextField("", text: .constant("")).dsFieldChrome().frame(width: fieldWidth)
        ).fittingSize.height
        let prominentFieldHeight = NSHostingView(
            rootView: TextField("", text: .constant("")).dsFieldChrome(isProminent: true).frame(width: fieldWidth)
        ).fittingSize.height
        let fieldWithOwnFocusStateHeight = NSHostingView(
            rootView: FieldWithItsOwnFocusState().frame(width: fieldWidth)
        ).fittingSize.height
        #expect(plainFieldHeight == 32)
        #expect(prominentFieldHeight == 38)
        #expect(fieldWithOwnFocusStateHeight == 32)
    }

    /// A text field that wraps over several lines (`axis: .vertical`) must show them, not be cut to one line's height.
    @Test func aMultilineFieldIsAtLeastThirtyTwoPointsTallAndGrowsWithItsLines() {
        let fieldWidth: CGFloat = 300
        func heightOfMultilineField(reservingLines lineCount: Int) -> CGFloat {
            NSHostingView(
                rootView: TextField("", text: .constant(""), axis: .vertical)
                    .lineLimit(lineCount, reservesSpace: true)
                    .dsFieldChrome(isMultiline: true)
                    .frame(width: fieldWidth)
            ).fittingSize.height
        }
        let oneLineHeight = heightOfMultilineField(reservingLines: 1)
        let twoLinesHeight = heightOfMultilineField(reservingLines: 2)
        let fiveLinesHeight = heightOfMultilineField(reservingLines: 5)
        #expect(oneLineHeight >= 32)
        #expect(twoLinesHeight > oneLineHeight)
        #expect(fiveLinesHeight > twoLinesHeight + 30, "five reserved lines are far taller than two")
    }

    /// The example in an empty field must read as an example: the tertiary text
    /// colour, plainly lighter than what is typed (the primary one), yet still
    /// readable on the field's own fill in light and dark.
    @Test func aFieldsExampleTextIsTheTertiaryColourAndPlainlyLighterThanTypedText() {
        #expect(DSFieldChrome.promptColor == DS.Colors.textTertiary)
        #expect(DSFieldChrome.typedTextColor(isEnabled: true) == DS.Colors.textPrimary)

        func relativeLuminance(_ color: Color, colorScheme: ColorScheme) -> Double {
            var environment = EnvironmentValues()
            environment.colorScheme = colorScheme
            let resolvedColor = color.resolve(in: environment)
            func linear(_ component: Float) -> Double {
                let value = Double(component)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(resolvedColor.red) + 0.7152 * linear(resolvedColor.green) + 0.0722 * linear(resolvedColor.blue)
        }
        func contrastRatio(_ color: Color, against fill: Color, colorScheme: ColorScheme) -> Double {
            let first = relativeLuminance(color, colorScheme: colorScheme)
            let second = relativeLuminance(fill, colorScheme: colorScheme)
            return (max(first, second) + 0.05) / (min(first, second) + 0.05)
        }
        for colorScheme in [ColorScheme.light, .dark] {
            let exampleContrast = contrastRatio(DSFieldChrome.promptColor, against: DS.Colors.surface1, colorScheme: colorScheme)
            let typedContrast = contrastRatio(DSFieldChrome.typedTextColor(isEnabled: true), against: DS.Colors.surface1, colorScheme: colorScheme)
            #expect(exampleContrast >= 4.5, "an example stays readable in \(colorScheme)")
            #expect(typedContrast >= exampleContrast * 2, "typed text is plainly stronger than an example in \(colorScheme)")
        }
    }

    /// The bugs this guards: a foreground colour set on the field also coloured
    /// its example, and macOS 26 draws a field's own prompt in the system's
    /// placeholder grey, nearly as strong as typed text in dark mode: either way
    /// an empty field looked filled in. Draws the same words as an example and as
    /// typed text, and compares the strongest pixel of each.
    @Test func anExampleInAnEmptyFieldIsDrawnLighterThanTheSameWordsTyped() async throws {
        func greyLevel(of color: Color, colorScheme: ColorScheme) -> Double {
            var environment = EnvironmentValues()
            environment.colorScheme = colorScheme
            let resolvedColor = color.resolve(in: environment)
            return (0.299 * Double(resolvedColor.red) + 0.587 * Double(resolvedColor.green) + 0.114 * Double(resolvedColor.blue)) * 255
        }
        for (appearanceName, colorScheme) in [(NSAppearance.Name.aqua, ColorScheme.light), (.darkAqua, .dark)] {
            let fillGreyLevel = greyLevel(of: DS.Colors.surface1, colorScheme: colorScheme)
            // How far each colour sits from the fill; a drawn word reaches about 97% of it.
            let expectedExampleStrength = abs(greyLevel(of: DSFieldChrome.promptColor, colorScheme: colorScheme) - fillGreyLevel)
            let expectedTypedStrength = abs(greyLevel(of: DSFieldChrome.typedTextColor(isEnabled: true), colorScheme: colorScheme) - fillGreyLevel)

            let fieldSize = NSSize(width: 240, height: 32)
            let exampleBitmaps = try await renderedBitmaps(
                of: TextField("Name", text: .constant(""), prompt: DS.noFieldPrompt)
                    .dsFieldExample("Juniper", isShown: true)
                    .dsFieldChrome(),
                size: fieldSize,
                appearanceName: appearanceName
            )
            let typedBitmaps = try await renderedBitmaps(
                of: TextField("Name", text: .constant("Juniper"), prompt: DS.noFieldPrompt)
                    .dsFieldExample("Juniper", isShown: false)
                    .dsFieldChrome(),
                size: fieldSize,
                appearanceName: appearanceName
            )
            for (exampleBitmap, typedBitmap) in zip(exampleBitmaps, typedBitmaps) {
                let renderingName = "\(colorScheme) at \(pixelsPerPoint(of: typedBitmap))×"
                let exampleStrength = strongestTextStrength(in: exampleBitmap)
                let typedStrength = strongestTextStrength(in: typedBitmap)
                #expect(
                    typedStrength > expectedTypedStrength * 0.9,
                    "the typed words (\(typedStrength)) are drawn in the primary colour (about \(expectedTypedStrength)) in \(renderingName)"
                )
                #expect(
                    exampleStrength > expectedExampleStrength * 0.8,
                    "the example (\(exampleStrength)) is still drawn (about \(expectedExampleStrength)) in \(renderingName)"
                )
                #expect(
                    exampleStrength < expectedExampleStrength * 1.08,
                    "the example (\(exampleStrength)) is drawn in the tertiary colour (about \(expectedExampleStrength)), not a darker one, in \(renderingName)"
                )
                #expect(
                    exampleStrength < typedStrength * 0.8,
                    "the example (\(exampleStrength)) is plainly lighter than typed text (\(typedStrength)) in \(renderingName)"
                )
            }
        }
    }

    /// The example is drawn over the field, not by it, so it must sit exactly where typed words start: the same
    /// left edge and the same line, in a one-line field and in one that wraps. Drawn at 2×, it may be off by a pixel.
    @Test func anExampleStartsWhereTypedWordsStart() async throws {
        let fieldSize = NSSize(width: 240, height: 32)
        for isMultiline in [false, true] {
            func field(text: String) -> some View {
                Group {
                    if isMultiline {
                        TextField("Name", text: .constant(text), prompt: DS.noFieldPrompt, axis: .vertical)
                            .dsFieldExample("Juniper", isShown: text.isEmpty, isMultiline: true)
                            .dsFieldChrome(isMultiline: true)
                    } else {
                        TextField("Name", text: .constant(text), prompt: DS.noFieldPrompt)
                            .dsFieldExample("Juniper", isShown: text.isEmpty)
                            .dsFieldChrome()
                    }
                }
            }
            let exampleBitmaps = try await renderedBitmaps(of: field(text: ""), size: fieldSize, appearanceName: .aqua)
            let typedBitmaps = try await renderedBitmaps(of: field(text: "Juniper"), size: fieldSize, appearanceName: .aqua)
            for (exampleBitmap, typedBitmap) in zip(exampleBitmaps, typedBitmaps) {
                let renderingName = "\(isMultiline ? "a wrapping" : "a one-line") field at \(pixelsPerPoint(of: typedBitmap))×"
                let exampleInk = try #require(textInkBounds(in: exampleBitmap), "the example is drawn in \(renderingName)")
                let typedInk = try #require(textInkBounds(in: typedBitmap), "the typed words are drawn in \(renderingName)")
                #expect(abs(exampleInk.minColumn - typedInk.minColumn) <= 1, "same left edge in \(renderingName): \(exampleInk) vs \(typedInk)")
                #expect(abs(exampleInk.minRow - typedInk.minRow) <= 1, "same top in \(renderingName): \(exampleInk) vs \(typedInk)")
                #expect(abs(exampleInk.maxRow - typedInk.maxRow) <= 1, "same bottom in \(renderingName): \(exampleInk) vs \(typedInk)")
            }
        }
    }

    /// The pixels inside a rendered field that are plainly not its fill (more than a quarter of the way to the
    /// strongest one): where its words are drawn. Nil when nothing is drawn.
    private func textInkBounds(in fieldBitmap: NSBitmapImageRep) -> (minColumn: Int, minRow: Int, maxRow: Int)? {
        let pixelsPerPoint = pixelsPerPoint(of: fieldBitmap)
        func greyLevel(atColumn column: Int, row: Int) -> Double {
            guard let pixelColor = fieldBitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { return 0 }
            return (0.299 * pixelColor.redComponent + 0.587 * pixelColor.greenComponent + 0.114 * pixelColor.blueComponent) * 255
        }
        let fillGreyLevel = greyLevel(atColumn: fieldBitmap.pixelsWide - 7 * pixelsPerPoint, row: fieldBitmap.pixelsHigh / 2)
        let inkThreshold = strongestTextStrength(in: fieldBitmap) / 4
        guard inkThreshold > 0 else { return nil }
        let horizontalInset = 4 * pixelsPerPoint
        let verticalInset = 3 * pixelsPerPoint
        var inkBounds: (minColumn: Int, minRow: Int, maxRow: Int)? = nil
        for column in horizontalInset..<(fieldBitmap.pixelsWide - horizontalInset) {
            for row in verticalInset..<(fieldBitmap.pixelsHigh - verticalInset)
            where abs(greyLevel(atColumn: column, row: row) - fillGreyLevel) > inkThreshold {
                let previous = inkBounds ?? (minColumn: column, minRow: row, maxRow: row)
                inkBounds = (min(previous.minColumn, column), min(previous.minRow, row), max(previous.maxRow, row))
            }
        }
        return inkBounds
    }

    /// How far the strongest pixel inside a rendered field is from the field's own fill, on the 0...255 grey scale.
    private func strongestTextStrength(in fieldBitmap: NSBitmapImageRep) -> Double {
        let pixelsPerPoint = pixelsPerPoint(of: fieldBitmap)
        func greyLevel(atColumn column: Int, row: Int) -> Double {
            guard let pixelColor = fieldBitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { return 0 }
            return (0.299 * pixelColor.redComponent + 0.587 * pixelColor.greenComponent + 0.114 * pixelColor.blueComponent) * 255
        }
        // The blank right-hand side of the field, 7 pt in from its end, is its fill.
        let fillGreyLevel = greyLevel(atColumn: fieldBitmap.pixelsWide - 7 * pixelsPerPoint, row: fieldBitmap.pixelsHigh / 2)
        var strongestDifference = 0.0
        // 4 pt in from the sides and 3 pt from the top and bottom: inside the border and its rounded corners, where
        // only the words are drawn.
        let horizontalInset = 4 * pixelsPerPoint
        let verticalInset = 3 * pixelsPerPoint
        for column in horizontalInset..<(fieldBitmap.pixelsWide - horizontalInset) {
            for row in verticalInset..<(fieldBitmap.pixelsHigh - verticalInset) {
                strongestDifference = max(strongestDifference, abs(greyLevel(atColumn: column, row: row) - fillGreyLevel))
            }
        }
        return strongestDifference
    }

    /// A search field is the brand field with a magnifier before its text: no taller than any other field.
    @Test func aSearchFieldWithItsMagnifierIsStillThirtyTwoPointsTall() {
        let fieldWidth: CGFloat = 300
        let searchFieldHeight = NSHostingView(
            rootView: TextField("Search", text: .constant(""), prompt: DS.noFieldPrompt)
                .dsFieldExample("Search", isShown: true)
                .dsFieldChrome(hasSearchGlyph: true)
                .frame(width: fieldWidth)
        ).fittingSize.height
        #expect(searchFieldHeight == 32)
    }

    /// Every `DSTextField` can be named for VoiceOver: by its label when it has one, otherwise by the name its
    /// caller must give (the initialiser without a label asks for it, so an unnamed field cannot be written).
    @Test func aTextFieldIsNamedForVoiceOverByItsLabelOrByTheNameItsCallerGives() {
        let labelledField = DSTextField(label: "What it's for (optional)", example: nil, text: .constant(""))
        #expect(labelledField.label == "What it's for (optional)")
        #expect(labelledField.voiceOverName == "What it's for (optional)")

        let fieldWithoutALabel = DSTextField(unlabelled: "When I say", example: "my email", text: .constant(""))
        #expect(fieldWithoutALabel.label == nil)
        #expect(fieldWithoutALabel.voiceOverName == "When I say")
    }

    @Test func aLabelSitsSixPointsAboveItsField() {
        let labelHeight = NSHostingView(rootView: DSFieldLabel("Name").fixedSize()).fittingSize.height
        let labelledFieldHeight = NSHostingView(
            rootView: DSLabelledField(label: "Name") { Color.clear.frame(height: 32) }.frame(width: 300)
        ).fittingSize.height
        #expect(abs(labelledFieldHeight - (labelHeight + 6 + 32)) < 0.5)
    }

    /// The neutral badge's fill is the quiet panel's own, so it is the only tone that needs an edge.
    @Test func onlyTheNeutralBadgeHasAnEdge() {
        #expect(DSStatusTone.neutral.edgeColor == DS.Colors.borderSubtle)
        for toneWithoutEdge in [DSStatusTone.info, .success, .warning, .danger, .violet] {
            #expect(toneWithoutEdge.edgeColor == nil)
        }
        #expect(DSStatusTone.neutral.backgroundColor == DS.Colors.surface2)
    }

    @Test func aBadgeIsADotAndAWordAtLeastTwentyFourPointsTall() {
        for tone in [DSStatusTone.neutral, .info, .success, .warning, .danger, .violet] {
            let badgeSize = NSHostingView(rootView: DSStatusBadge(text: "Running", tone: tone).fixedSize()).fittingSize
            // 13 pt type is about 16 pt of line, with 4 pt above and below.
            #expect(badgeSize.height >= 24 && badgeSize.height <= 26, "\(tone) badge is \(badgeSize.height) pt tall")
            // 12 + 6 + 8 + the word + 12.
            #expect(badgeSize.width > 12 + 6 + 8 + 12)
        }
    }

    @Test func aTooltipIsNeverWiderThanTwoHundredFortyPointsAndWrapsBeyondThat() {
        let shortTooltipSize = NSHostingView(rootView: DSTooltipLabel(text: "Close").fixedSize()).fittingSize
        let longTooltipSize = NSHostingView(
            rootView: DSTooltipLabel(text: "Stops the reply, clears the pointer and anything drawn, and returns the shortcut to listening").fixedSize()
        ).fittingSize
        #expect(shortTooltipSize.width < 240)
        #expect(longTooltipSize.width <= 240)
        #expect(longTooltipSize.width > 200, "a long tooltip fills its width before it wraps")
        #expect(longTooltipSize.height > shortTooltipSize.height)
        #expect(DSTooltipLabel.maximumWidth == 240)
    }

    @Test func aKeycapKeepsItsTextAsGivenAndTakesOnNightOnlyWhenAsked() {
        #expect(DSKeycap("Esc").keyName == "Esc")
        #expect(DSKeycap("esc").keyName == "esc")
        #expect(DSKeycap("⌘").isOnNight == false)
        #expect(DSKeycap("Control", isOnNight: true).isOnNight)
    }

    // MARK: - On the person's screen

    @Test func theListeningDotFollowsTheMicrophoneAndRestsUnderReduceMotion() {
        #expect(ListeningDotView.scale(forAudioPowerLevel: 0, reduceMotion: false) == 1)
        #expect(ListeningDotView.scale(forAudioPowerLevel: 1, reduceMotion: false) == 1.5)
        let quietScale = ListeningDotView.scale(forAudioPowerLevel: 0.1, reduceMotion: false)
        #expect(quietScale > 1 && quietScale < 1.5)
        #expect(ListeningDotView.scale(forAudioPowerLevel: 1, reduceMotion: true) == 1)
    }

    /// The pill and the caption panel are night all the way through (the same in light and dark, no see-through):
    /// a pixel in the padding at the end of each is night and fully opaque, which a 94% fill would not be.
    @Test func theStatusPillAndTheCaptionPanelAreSolidNightInLightAndDark() async throws {
        // Night, read back in sRGB (see `drawnBitmap`); the difference allowed is rounding, a few steps of 255.
        let nightRed = CGFloat(0x1F) / 255
        let nightGreen = CGFloat(0x1E) / 255
        let nightBlue = CGFloat(0x4A) / 255
        let allowedDifference: CGFloat = 0.03
        var captionTranscript = LiveCaptionTranscript()
        captionTranscript.advance(sentence: "Open the Share menu.", revealedCharacterCount: 20)

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let pillSize = NSHostingView(rootView: CompanionStatusPillView(statusPillPhase: .thinking, audioPowerLevel: 0)).fittingSize
            let pillBitmaps = try await renderedBitmaps(
                of: CompanionStatusPillView(statusPillPhase: .thinking, audioPowerLevel: 0),
                size: pillSize,
                appearanceName: appearanceName
            )
            for pillBitmap in pillBitmaps {
                let pixelsPerPoint = pixelsPerPoint(of: pillBitmap)
                let renderingName = "\(appearanceName.rawValue) at \(pixelsPerPoint)×"
                // 4 pt in from the right end, halfway down: inside the capsule's curve and its edge, past the words.
                let pillPixel = try #require(
                    pillBitmap.colorAt(x: pillBitmap.pixelsWide - 4 * pixelsPerPoint, y: pillBitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
                )
                #expect(pillPixel.alphaComponent > 0.99, "the pill is solid in \(renderingName), not see-through")
                #expect(abs(pillPixel.redComponent - nightRed) < allowedDifference, "the pill is night in \(renderingName), not \(pillPixel)")
                #expect(abs(pillPixel.greenComponent - nightGreen) < allowedDifference, "the pill is night in \(renderingName), not \(pillPixel)")
                #expect(abs(pillPixel.blueComponent - nightBlue) < allowedDifference, "the pill is night in \(renderingName), not \(pillPixel)")
            }

            let captionSize = NSHostingView(rootView: LiveCaptionPanel(transcript: captionTranscript)).fittingSize
            let captionBitmaps = try await renderedBitmaps(
                of: LiveCaptionPanel(transcript: captionTranscript),
                size: captionSize,
                appearanceName: appearanceName
            )
            for captionBitmap in captionBitmaps {
                let pixelsPerPoint = pixelsPerPoint(of: captionBitmap)
                let renderingName = "\(appearanceName.rawValue) at \(pixelsPerPoint)×"
                // 8 pt in from the left end, halfway down: in the panel's padding, before the words.
                let captionPixel = try #require(
                    captionBitmap.colorAt(x: 8 * pixelsPerPoint, y: captionBitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
                )
                #expect(captionPixel.alphaComponent > 0.99, "the captions are solid in \(renderingName), not see-through")
                #expect(abs(captionPixel.redComponent - nightRed) < allowedDifference, "the captions are night in \(renderingName), not \(captionPixel)")
                #expect(abs(captionPixel.greenComponent - nightGreen) < allowedDifference, "the captions are night in \(renderingName), not \(captionPixel)")
                #expect(abs(captionPixel.blueComponent - nightBlue) < allowedDifference, "the captions are night in \(renderingName), not \(captionPixel)")
            }
        }
    }

    /// The pixel scales every rendering test checks: 1× (the hosted CI runners' displays) and 2× (a Retina Mac).
    private static let checkedPixelsPerPoint = [1, 2]

    /// Draws `view` at `size` in an offscreen window with the given appearance and returns its pixels, once at each
    /// of `checkedPixelsPerPoint`.
    private func renderedBitmaps<RenderedView: View>(
        of view: RenderedView,
        size: NSSize,
        appearanceName: NSAppearance.Name
    ) async throws -> [NSBitmapImageRep] {
        let hostingView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hostingView.frame = NSRect(origin: .zero, size: size)
        let offscreenWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.appearance = NSAppearance(named: appearanceName)
        offscreenWindow.contentView = hostingView
        offscreenWindow.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        hostingView.layoutSubtreeIfNeeded()
        defer { offscreenWindow.orderOut(nil) }
        return try Self.checkedPixelsPerPoint.map { pixelsPerPoint in
            try drawnBitmap(of: hostingView, pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// Draws `hostingView` into a new bitmap with `pixelsPerPoint` pixels to the point. AppKit draws the view afresh
    /// at that scale rather than copying the window's own backing, so the pixels are the same whether the display the
    /// test runs on is 1× or 2×.
    private func drawnBitmap(of hostingView: NSView, pixelsPerPoint: Int) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((hostingView.bounds.width * CGFloat(pixelsPerPoint)).rounded(.up)),
            pixelsHigh: Int((hostingView.bounds.height * CGFloat(pixelsPerPoint)).rounded(.up)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            // The space AppKit's own caching bitmap uses. Read a pixel's colour with `usingColorSpace(.sRGB)`, the
            // space the brand's colours are given in, to compare it with a token.
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        bitmap.size = hostingView.bounds.size
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        return bitmap
    }

    /// How many pixels a rendered bitmap has to each point, read from the bitmap itself.
    private func pixelsPerPoint(of bitmap: NSBitmapImageRep) -> Int {
        Int((CGFloat(bitmap.pixelsWide) / bitmap.size.width).rounded())
    }

    /// The notepad's window is exactly its card, and macOS draws the shadow outside the window. A shadow drawn inside
    /// the window would need a margin of faint pixels around the card, and the window server gives every click on a
    /// pixel that isn't fully clear to the window: clicks meant for the app underneath would land on the notepad (or
    /// drag it). So the card must reach every edge of the view the window is sized to: the middle of each edge is
    /// solid card, not clear room. (Dark is where a drawn shadow was strongest.)
    @Test func theNotepadsCardFillsItsWindowSoNoClearMarginTakesClicks() async throws {
        let notepadPanelModel = NotepadPanelModel(secondsBetweenLines: 0)
        notepadPanelModel.open(title: "Steps")
        notepadPanelModel.append(markdownLine: "1. Select the files")
        let notepadView = FloatingNotepadView(
            notepadPanelModel: notepadPanelModel,
            maximumContentHeight: 400,
            onClose: {},
            onPreferredHeightChange: { _ in },
            onHeaderDragChanged: { _ in },
            onHeaderDragEnded: {}
        )
        let hostingView = NSHostingView(rootView: notepadView)
        hostingView.frame = NSRect(origin: .zero, size: hostingView.fittingSize)
        let offscreenWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: hostingView.frame.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.appearance = NSAppearance(named: .darkAqua)
        offscreenWindow.contentView = hostingView
        offscreenWindow.orderFrontRegardless()
        defer { offscreenWindow.orderOut(nil) }
        // The lines are measured once laid out; then the view asks for its real height and the window follows.
        try await Task.sleep(for: .milliseconds(300))
        hostingView.layoutSubtreeIfNeeded()
        let settledWindowSize = hostingView.fittingSize
        offscreenWindow.setContentSize(settledWindowSize)
        hostingView.frame = NSRect(origin: .zero, size: settledWindowSize)
        try await Task.sleep(for: .milliseconds(300))
        hostingView.layoutSubtreeIfNeeded()
        #expect(settledWindowSize.width == FloatingNotepadView.width, "the window is the card's width, with no margin")
        #expect(settledWindowSize.height > FloatingNotepadView.headerHeight + 1, "a line was laid out")

        for pixelsPerPoint in Self.checkedPixelsPerPoint {
            let windowBitmap = try drawnBitmap(of: hostingView, pixelsPerPoint: pixelsPerPoint)
            #expect(self.pixelsPerPoint(of: windowBitmap) == pixelsPerPoint)
            let middleColumn = windowBitmap.pixelsWide / 2
            let middleRow = windowBitmap.pixelsHigh / 2
            let edgeMiddles: [(name: String, column: Int, row: Int)] = [
                ("top", middleColumn, 0),
                ("bottom", middleColumn, windowBitmap.pixelsHigh - 1),
                ("left", 0, middleRow),
                ("right", windowBitmap.pixelsWide - 1, middleRow),
            ]
            for edgeMiddle in edgeMiddles {
                let edgeAlpha = windowBitmap.colorAt(x: edgeMiddle.column, y: edgeMiddle.row)?.alphaComponent ?? 0
                #expect(
                    edgeAlpha > 0.99,
                    "the middle of the window's \(edgeMiddle.name) edge has an alpha of \(edgeAlpha) at \(pixelsPerPoint)×, not solid card"
                )
            }
        }
    }

    /// The notepad's steps are numbered circles; a chat reply's numbered list keeps "1." as text.
    @Test func onlyTheNotepadsOwnTextStyleDrawsItsNumbersInCircles() {
        #expect(NotepadContentView.TextStyle.notepad.drawsNumbersInCircles)
        #expect(!NotepadContentView.TextStyle.chatReply.drawsNumbersInCircles)
    }

    @Test func aFactListHasOneRowPerFactInTheOrderGiven() {
        let facts = ["Runs on your Mac", "Keys stay in the Keychain", "Nothing leaves without you"]
        #expect(DSFactList(facts: facts).facts == facts)
        let threeRowsSize = NSHostingView(rootView: DSFactList(facts: facts).fixedSize()).fittingSize
        let oneRowSize = NSHostingView(rootView: DSFactList(facts: [facts[0]]).fixedSize()).fittingSize
        // Three rows and two 6 pt gaps.
        #expect(abs(threeRowsSize.height - (oneRowSize.height * 3 + 12)) < 1.5)
    }

    /// Two facts that read the same are still two rows, each its own, not one row shown twice.
    @Test func aFactListGivesFactsThatReadTheSameARowEach() {
        let repeatedFacts = ["Stays on this Mac", "Stays on this Mac", "Stays on this Mac"]
        let threeRepeatedRowsSize = NSHostingView(rootView: DSFactList(facts: repeatedFacts).fixedSize()).fittingSize
        let oneRowSize = NSHostingView(rootView: DSFactList(facts: [repeatedFacts[0]]).fixedSize()).fittingSize
        #expect(abs(threeRepeatedRowsSize.height - (oneRowSize.height * 3 + 12)) < 1.5)
    }

    /// VoiceOver reads each fact as its sentence alone: the tick is decoration, never "checkmark, …".
    @Test func aFactListReadsEachFactAloneWithoutItsTick() async throws {
        let facts = ["No elfhub account or server", "You choose the model"]
        let hostingView = NSHostingView(rootView: DSFactList(facts: facts).fixedSize())
        hostingView.frame = NSRect(origin: .zero, size: hostingView.fittingSize)
        let offscreenWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: hostingView.fittingSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.contentView = hostingView
        offscreenWindow.orderFrontRegardless()
        defer { offscreenWindow.orderOut(nil) }
        hostingView.layoutSubtreeIfNeeded()

        // SwiftUI builds a view's Accessibility tree only once an assistive
        // client asks; a question to this app's own windows wakes it, as
        // VoiceOver would.
        func askForThisAppsOwnWindows() {
            var ownWindowsValue: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier),
                kAXWindowsAttribute as CFString,
                &ownWindowsValue
            )
        }

        // SwiftUI's nodes answer the Accessibility methods but don't cast to
        // NSAccessibilityProtocol in Swift, so they are read by name.
        func readAccessibilityValue(_ getterName: String, from accessibilityObject: NSObject) -> Any? {
            guard accessibilityObject.responds(to: NSSelectorFromString(getterName)) else { return nil }
            return accessibilityObject.value(forKey: getterName)
        }
        func spokenElements(under accessibilityParent: NSObject) -> [(role: String, label: String)] {
            var collectedElements: [(role: String, label: String)] = []
            let accessibilityChildren = readAccessibilityValue("accessibilityChildren", from: accessibilityParent) as? [Any] ?? []
            for case let accessibilityChild as NSObject in accessibilityChildren {
                if readAccessibilityValue("isAccessibilityElement", from: accessibilityChild) as? Bool == true {
                    let accessibilityLabel = readAccessibilityValue("accessibilityLabel", from: accessibilityChild) as? String ?? ""
                    let accessibilityValue = readAccessibilityValue("accessibilityValue", from: accessibilityChild) as? String ?? ""
                    collectedElements.append((
                        role: readAccessibilityValue("accessibilityRole", from: accessibilityChild) as? String ?? "",
                        label: accessibilityLabel.isEmpty ? accessibilityValue : accessibilityLabel
                    ))
                }
                collectedElements += spokenElements(under: accessibilityChild)
            }
            return collectedElements
        }

        // Ask again every 100 ms until a label per fact has been built, for up to 5 s: how long the tree takes to
        // wake differs from Mac to Mac.
        var spokenElementsOfTheList = spokenElements(under: hostingView)
        let latestWakingTime = ContinuousClock.now + .seconds(5)
        while spokenElementsOfTheList.filter({ !$0.label.isEmpty }).count < facts.count && ContinuousClock.now < latestWakingTime {
            askForThisAppsOwnWindows()
            try await Task.sleep(for: .milliseconds(100))
            spokenElementsOfTheList = spokenElements(under: hostingView)
        }

        func checkWhatVoiceOverReads() {
            #expect(spokenElementsOfTheList.map(\.label).filter { !$0.isEmpty } == facts)
            #expect(!spokenElementsOfTheList.contains { $0.role == NSAccessibility.Role.image.rawValue })
        }
        if spokenElementsOfTheList.isEmpty {
            // No tree at all: the test host had no Accessibility answer to wake SwiftUI with (an unsigned build on a
            // CI runner that hasn't been given Accessibility, for example). That says nothing about the list, so it
            // is a known issue there; wherever a tree is built, what it reads is checked in full.
            withKnownIssue("SwiftUI built no Accessibility tree in this test host", isIntermittent: true) {
                checkWhatVoiceOverReads()
            }
        } else {
            checkWhatVoiceOverReads()
        }
    }

    /// The system's blue focus ring is kept on every button, so keyboard focus can never go missing; the app adds
    /// its own white ring only where a blue one would be hard to see, on blue or night.
    @Test func onlyTheButtonsOnBlueOrNightDrawTheirOwnFocusRing() {
        #expect(DSButtonKind.inverted.drawsOwnFocusRing)
        #expect(DSButtonKind.invertedOutline.drawsOwnFocusRing)
        for kindOnThePage in [DSButtonKind.primary, .secondary, .ghost, .danger, .destructiveSecondary] {
            #expect(!kindOnThePage.drawsOwnFocusRing, "\(kindOnThePage) keeps the system ring alone")
        }
    }

    /// The glyphs CoreText actually draws for a string, after any contextual substitution the font's features apply.
    private func drawnGlyphs(for text: String, font: CTFont) -> [CGGlyph] {
        let attributedText = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributedText)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var glyphs: [CGGlyph] = []
        for run in runs {
            var runGlyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &runGlyphs)
            glyphs += runGlyphs
        }
        return glyphs
    }

    @Test func literalMonoIsJetBrainsMonoWithContextualAlternatesOff() throws {
        BrandFonts.registerBundledFontsIfNeeded()
        let literalMonoFont = BrandFonts.literalMonoFont(size: 12)
        #expect(CTFontCopyPostScriptName(literalMonoFont) as String == "JetBrainsMono-Regular")
        #expect(CTFontGetSize(literalMonoFont) == 12)

        // The feature setting that switches contextual alternates (type 36), which is where this font keeps all its ligatures, off.
        let featureSettings = try #require(
            CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(literalMonoFont), kCTFontFeatureSettingsAttribute) as? [[String: Any]]
        )
        func selector(forFeatureType featureType: Int) -> Int? {
            featureSettings.first { ($0[kCTFontFeatureTypeIdentifierKey as String] as? Int) == featureType }?[kCTFontFeatureSelectorIdentifierKey as String] as? Int
        }
        #expect(selector(forFeatureType: kContextualAlternatesType) == kContextualAlternatesOffSelector)

        // What that means on screen: "<!--" and "-->" are drawn as the plain characters they are, where the
        // brand's own mono (ligatures on) draws them as arrow and comment shapes.
        let plainBrandMonoFont = CTFontCreateWithName("JetBrainsMono-Regular" as CFString, 12, nil)
        for sampleText in ["<!--", "-->", "=>", "!=="] {
            let characters = Array(sampleText.utf16)
            var nominalGlyphs = [CGGlyph](repeating: 0, count: characters.count)
            #expect(CTFontGetGlyphsForCharacters(plainBrandMonoFont, characters, &nominalGlyphs, characters.count))
            #expect(drawnGlyphs(for: sampleText, font: literalMonoFont) == nominalGlyphs, "\(sampleText) is drawn as typed")
            #expect(drawnGlyphs(for: sampleText, font: plainBrandMonoFont) != nominalGlyphs, "\(sampleText) is joined in the brand's own mono")
        }
    }

    @Test func theInterfaceIsSetInTheSystemFont() {
        // SF Pro, at the size and weight asked for — nothing bundled.
        #expect(DS.Typography.interface(size: 14, weight: .medium) == Font.system(size: 14, weight: .medium))
        #expect(DS.Typography.body == Font.system(size: 14, weight: .regular))
        #expect(DS.Typography.headingMedium == Font.system(size: 18, weight: .semibold))
        // Fraunces below 24 pt falls back to it too.
        #expect(DS.Typography.fraunces(size: 18) == Font.system(size: 18, weight: .semibold))
        #expect(BrandFonts.monoPostScriptName(for: .semibold) == "JetBrainsMono-Medium")
    }

    @Test func interIsNoLongerBundled() {
        let bundledFontFileNames = BrandFonts.bundledFontFileURLs(in: Bundle.main).map(\.lastPathComponent)
        #expect(!bundledFontFileNames.contains { $0.hasPrefix("Inter") })
        #expect(bundledFontFileNames.contains("Fraunces-Variable.ttf"))
        #expect(bundledFontFileNames.contains("JetBrainsMono-Regular.ttf"))
    }

    // MARK: - Avatars

    @Test func initialsComeFromTheFirstTwoWords() {
        #expect(ElfAvatarAppearance.initials(forName: "Juniper") == "J")
        #expect(ElfAvatarAppearance.initials(forName: "Dr Who") == "DW")
        #expect(ElfAvatarAppearance.initials(forName: "r2-d2") == "RD")
        #expect(ElfAvatarAppearance.initials(forName: "anne marie louise") == "AM")
        #expect(ElfAvatarAppearance.initials(forName: "🦊") == "E")
        #expect(ElfAvatarAppearance.initials(forName: "  ") == "E")
    }

    @Test func avatarFillsAreStableAndRespectTheUsersPick() {
        // Written out, not compared with a second call: a fill from a per-launch hash (`hashValue`) would match itself
        // within one run. These are FNV-1a of the id's bytes, modulo the six fills, the same on every launch and Mac.
        #expect(ElfAvatarAppearance.fillIndex(forElfIdentifier: "juniper", avatarColorIndex: nil) == 2)
        #expect(ElfAvatarAppearance.fillIndex(forElfIdentifier: "wren", avatarColorIndex: nil) == 3)
        #expect(ElfAvatarAppearance.fillIndex(forElfIdentifier: "juniper", avatarColorIndex: 4) == 4)
        #expect(ElfAvatarAppearance.fillIndex(forElfIdentifier: "juniper", avatarColorIndex: 7) == 1)
        #expect(ElfAvatarAppearance.fillIndex(forElfIdentifier: "juniper", avatarColorIndex: -1) == 5)
    }

    @Test func elfJSONWithoutAnAvatarColorStillLoads() throws {
        let olderElfJSON = #"{"schemaVersion":1,"identity":{"name":"Juniper","emoji":"🌿"}}"#
        let configuration = try JSONDecoder().decode(ElfConfiguration.self, from: Data(olderElfJSON.utf8))
        #expect(configuration.identity.name == "Juniper")
        #expect(configuration.identity.avatarColorIndex == nil)

        var pickedConfiguration = configuration
        pickedConfiguration.identity.avatarColorIndex = 3
        let roundTripped = try JSONDecoder().decode(ElfConfiguration.self, from: JSONEncoder().encode(pickedConfiguration))
        #expect(roundTripped.identity.avatarColorIndex == 3)
    }

    @Test func taskStatesUseTheBrandsToneTable() {
        #expect(ElfTaskStatus.running.statusTone == .info)
        #expect(ElfTaskStatus.needsInput.statusTone == .warning)
        #expect(ElfTaskStatus.done.statusTone == .success)
        #expect(ElfTaskStatus.failed.statusTone == .danger)
        #expect(ElfTaskStatus.queued.statusTone == .neutral)
        #expect(ElfTaskStatus.cancelled.statusTone == .neutral)
    }
}
