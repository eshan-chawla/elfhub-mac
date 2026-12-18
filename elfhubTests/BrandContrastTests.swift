//
//  BrandContrastTests.swift
//  elfhubTests
//
//  The brand's colour pairs are readable in light and dark: text reaches
//  4.5 to 1 (WCAG 2 AA) on every surface it sits on, and shapes and rings
//  reach 3 to 1. The ratios come from the resolved colours themselves, so
//  a token changed to a paler value fails here before anyone sees it.
//

import Foundation
import SwiftUI
import Testing
@testable import elfhub

@MainActor
struct BrandContrastTests {

    private static let colorSchemesUnderTest: [ColorScheme] = [.light, .dark]

    private static let minimumContrastForText = 4.5
    private static let minimumContrastForShapesAndRings = 3.0

    // MARK: - WCAG 2 contrast ratio

    /// The relative luminance of a colour as WCAG 2 defines it. The resolved
    /// components are gamma-encoded sRGB, so each is linearised first.
    private func relativeLuminance(of color: Color, colorScheme: ColorScheme) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let resolvedColor = color.resolve(in: environment)

        func linearisedChannel(_ gammaEncodedChannel: Float) -> Double {
            let channel = Double(gammaEncodedChannel)
            if channel <= 0.04045 {
                return channel / 12.92
            }
            return pow((channel + 0.055) / 1.055, 2.4)
        }

        let linearRed = linearisedChannel(resolvedColor.red)
        let linearGreen = linearisedChannel(resolvedColor.green)
        let linearBlue = linearisedChannel(resolvedColor.blue)
        return 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue
    }

    /// The contrast ratio between two colours in one appearance, from 1 (the
    /// same) to 21 (black on white), whichever of the two is lighter.
    private func contrastRatio(_ foregroundColor: Color, on backgroundColor: Color, colorScheme: ColorScheme) -> Double {
        let foregroundLuminance = relativeLuminance(of: foregroundColor, colorScheme: colorScheme)
        let backgroundLuminance = relativeLuminance(of: backgroundColor, colorScheme: colorScheme)
        let lighterLuminance = max(foregroundLuminance, backgroundLuminance)
        let darkerLuminance = min(foregroundLuminance, backgroundLuminance)
        return (lighterLuminance + 0.05) / (darkerLuminance + 0.05)
    }

    /// Expects one pair to reach a minimum, naming the pair and the appearance
    /// when it doesn't so a failure says exactly which token to change.
    private func expectContrast(
        _ foreground: (name: String, color: Color),
        on background: (name: String, color: Color),
        atLeast minimumContrast: Double,
        colorScheme: ColorScheme
    ) {
        let measuredContrast = contrastRatio(foreground.color, on: background.color, colorScheme: colorScheme)
        #expect(
            measuredContrast >= minimumContrast,
            "\(foreground.name) on \(background.name) in \(colorScheme): \(measuredContrast) is below \(minimumContrast)"
        )
    }

    // MARK: - Text

    @Test func textReachesFourPointFiveToOneOnEverySurfaceItSitsOn() {
        let textColors: [(name: String, color: Color)] = [
            ("textPrimary", DS.Colors.textPrimary),
            ("textSecondary", DS.Colors.textSecondary),
            ("textTertiary", DS.Colors.textTertiary),
            ("accentText", DS.Colors.accentText),
            ("success", DS.Colors.success),
            ("warning", DS.Colors.warning),
            ("destructiveText", DS.Colors.destructiveText),
        ]
        let surfaces: [(name: String, color: Color)] = [
            ("background", DS.Colors.background),
            ("surface1", DS.Colors.surface1),
            ("surface2", DS.Colors.surface2),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for textColor in textColors {
                for surface in surfaces {
                    expectContrast(textColor, on: surface, atLeast: Self.minimumContrastForText, colorScheme: colorScheme)
                }
            }
        }
    }

    @Test func labelsOnFilledAndTintedBackgroundsReachFourPointFiveToOne() {
        let labelsOnBackgrounds: [((name: String, color: Color), (name: String, color: Color))] = [
            (("accentSubtleText", DS.Colors.accentSubtleText), ("accentSubtle", DS.Colors.accentSubtle)),
            (("textOnAccent", DS.Colors.textOnAccent), ("accent", DS.Colors.accent)),
            (("textOnAccent", DS.Colors.textOnAccent), ("accentHover", DS.Colors.accentHover)),
            (("textOnAccent", DS.Colors.textOnAccent), ("destructive", DS.Colors.destructive)),
            (("white", Color.white), ("night", DS.Colors.night)),
            (("white", Color.white), ("elfPenLabel", DS.Colors.elfPenLabel)),
            (("success", DS.Colors.success), ("successSoft", DS.Colors.successSoft)),
            (("warning", DS.Colors.warning), ("warningSoft", DS.Colors.warningSoft)),
            (("destructiveText", DS.Colors.destructiveText), ("destructiveSoft", DS.Colors.destructiveSoft)),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for (label, background) in labelsOnBackgrounds {
                expectContrast(label, on: background, atLeast: Self.minimumContrastForText, colorScheme: colorScheme)
            }
        }
    }

    /// The small pills on Settings › Models' rows ("sees screen", "needs key", "not used yet") take their tone's colours
    /// from `ModelProviderRowBadge` itself, and sit on the page, on cards and on quiet panels.
    @Test func aModelRowsPillReadsAtFourPointFiveToOneOnEverySurfaceItSitsOn() {
        let surfaces: [(name: String, color: Color)] = [
            ("background", DS.Colors.background),
            ("surface1", DS.Colors.surface1),
            ("surface2", DS.Colors.surface2),
        ]
        let badgeTones: [(name: String, tone: ModelProviderRowBadge.Tone)] = [
            ("positive", .positive),
            ("neutral", .neutral),
            ("warning", .warning),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for (toneName, badgeTone) in badgeTones {
                let statusTone = ModelProviderRowBadge(text: "sees screen", tone: badgeTone).statusTone
                for surface in surfaces {
                    let pillFill = (
                        name: "the \(toneName) pill's fill on \(surface.name)",
                        color: colorBlended(statusTone.backgroundColor, over: surface.color, colorScheme: colorScheme)
                    )
                    expectContrast(
                        ("the \(toneName) pill's words", statusTone.textColor),
                        on: pillFill,
                        atLeast: Self.minimumContrastForText,
                        colorScheme: colorScheme
                    )
                }
            }
        }
    }

    /// A translucent colour laid over an opaque one, as the screen blends it, as one opaque colour. The row fills are
    /// washes over the sidebar, so contrast is measured against what they look like once blended.
    private func colorBlended(_ overlayColor: Color, over baseColor: Color, colorScheme: ColorScheme) -> Color {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let resolvedOverlay = overlayColor.resolve(in: environment)
        let resolvedBase = baseColor.resolve(in: environment)
        let overlayShare = resolvedOverlay.opacity
        return Color(
            .sRGB,
            red: Double(resolvedOverlay.red * overlayShare + resolvedBase.red * (1 - overlayShare)),
            green: Double(resolvedOverlay.green * overlayShare + resolvedBase.green * (1 - overlayShare)),
            blue: Double(resolvedOverlay.blue * overlayShare + resolvedBase.blue * (1 - overlayShare)),
            opacity: 1
        )
    }

    @Test func aSidebarRowsLabelReachesFourPointFiveToOneAndItsIconThreeToOneOnEveryFillItTakes() {
        let rowStates: [(name: String, state: SidebarRowState)] = [
            ("resting", .resting),
            ("hovered", .hovered),
            ("selected", .selected),
            ("currentArea", .currentArea),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for (stateName, rowState) in rowStates {
                let blendedRowFill = (
                    name: "sidebar row fill when \(stateName)",
                    color: colorBlended(rowState.fillColor, over: DS.Colors.sidebar, colorScheme: colorScheme)
                )
                expectContrast(
                    ("labelColor when \(stateName)", rowState.labelColor),
                    on: blendedRowFill,
                    atLeast: Self.minimumContrastForText,
                    colorScheme: colorScheme
                )
                expectContrast(
                    ("iconColor when \(stateName)", rowState.iconColor),
                    on: blendedRowFill,
                    atLeast: Self.minimumContrastForShapesAndRings,
                    colorScheme: colorScheme
                )
            }
        }
    }

    /// The two lists outside the sidebar that pick one row (the voice chooser and a run's steps) sit on the page or a
    /// card: the hover wash over them must still leave primary and secondary text readable, which the tertiary text
    /// colour does not on the quiet panel (so a filled row never draws its secondary line in it).
    @Test func textOnAHoveredListRowReachesFourPointFiveToOneOnEverySurfaceTheListSitsOn() {
        let surfaces: [(name: String, color: Color)] = [
            ("background", DS.Colors.background),
            ("surface1", DS.Colors.surface1),
            ("surface2", DS.Colors.surface2),
        ]
        let textColors: [(name: String, color: Color)] = [
            ("textPrimary", DS.Colors.textPrimary),
            ("textSecondary", DS.Colors.textSecondary),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for surface in surfaces {
                let hoveredRowFill = (
                    name: "hoverWash on \(surface.name)",
                    color: colorBlended(DS.Colors.hoverWash, over: surface.color, colorScheme: colorScheme)
                )
                for textColor in textColors {
                    expectContrast(textColor, on: hoveredRowFill, atLeast: Self.minimumContrastForText, colorScheme: colorScheme)
                }
            }
        }
    }

    /// The rest of the labels on night, blue and the soft violet: the quiet words on the status pill and the
    /// captions, a keycap on night, the inverted button (night on white), the welcome's words on both ends of its
    /// blue ground, and the violet badge. The translucent ones are measured once blended over night.
    @Test func labelsOnNightBlueAndVioletReachFourPointFiveToOne() {
        for colorScheme in Self.colorSchemesUnderTest {
            let labelsOnBackgrounds: [((name: String, color: Color), (name: String, color: Color))] = [
                (
                    ("textOnNightMuted", colorBlended(DS.Colors.textOnNightMuted, over: DS.Colors.night, colorScheme: colorScheme)),
                    ("night", DS.Colors.night)
                ),
                (
                    ("textOnNight", DS.Colors.textOnNight),
                    ("keycapFillOnNight over night", colorBlended(DS.Colors.keycapFillOnNight, over: DS.Colors.night, colorScheme: colorScheme))
                ),
                (("night", DS.Colors.night), ("white", Color.white)),
                (("textOnNight", DS.Colors.textOnNight), ("welcomeGroundTop", DS.Colors.welcomeGroundTop)),
                (("textOnNight", DS.Colors.textOnNight), ("welcomeGroundBottom", DS.Colors.welcomeGroundBottom)),
                (("violet", DS.Colors.violet), ("violetSoft", DS.Colors.violetSoft)),
            ]
            for (label, background) in labelsOnBackgrounds {
                expectContrast(label, on: background, atLeast: Self.minimumContrastForText, colorScheme: colorScheme)
            }
        }
    }

    /// The main Elf's "Main" tag takes its row's label colour, on its own tint laid over the row's fill, in every
    /// state the row takes.
    @Test func theMainTagReadsAtFourPointFiveToOneOnEveryFillItsRowTakes() {
        let rowStates: [(name: String, state: SidebarRowState)] = [
            ("resting", .resting),
            ("hovered", .hovered),
            ("selected", .selected),
            ("currentArea", .currentArea),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for (stateName, rowState) in rowStates {
                let rowFill = colorBlended(rowState.fillColor, over: DS.Colors.sidebar, colorScheme: colorScheme)
                let tagTint = MainElfSidebarRow.mainTagTint(isSelected: rowState == .selected)
                expectContrast(
                    ("the Main tag's words when \(stateName)", rowState.labelColor),
                    on: ("its tint over the row when \(stateName)", colorBlended(tagTint, over: rowFill, colorScheme: colorScheme)),
                    atLeast: Self.minimumContrastForText,
                    colorScheme: colorScheme
                )
            }
        }
    }

    // MARK: - Shapes and rings

    @Test func theFocusRingReachesThreeToOneOnThePageAndOnQuietPanels() {
        let surfaces: [(name: String, color: Color)] = [
            ("background", DS.Colors.background),
            ("surface2", DS.Colors.surface2),
        ]
        for colorScheme in Self.colorSchemesUnderTest {
            for surface in surfaces {
                expectContrast(
                    ("focusRing", DS.Colors.focusRing),
                    on: surface,
                    atLeast: Self.minimumContrastForShapesAndRings,
                    colorScheme: colorScheme
                )
            }
        }
    }

    @Test func whiteInitialsAreReadableOnEveryAvatarFill() {
        var avatarFills: [(name: String, color: Color)] = DS.Colors.elfAvatarFills.enumerated().map { fillIndex, fillColor in
            ("elfAvatarFills[\(fillIndex)]", fillColor)
        }
        avatarFills.append(("mainElfAvatarFill", DS.Colors.mainElfAvatarFill))
        avatarFills.append(("personAvatarFill", DS.Colors.personAvatarFill))

        for colorScheme in Self.colorSchemesUnderTest {
            for avatarFill in avatarFills {
                expectContrast(("white", Color.white), on: avatarFill, atLeast: Self.minimumContrastForText, colorScheme: colorScheme)
            }
        }
    }
}
