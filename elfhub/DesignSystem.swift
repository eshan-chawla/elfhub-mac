//
//  DesignSystem.swift
//  elfhub
//
//  The elfhub brand (brand guide v3, 29 November 2026) as code: the colors
//  in light and dark, the three typefaces and their scale, corner radii,
//  shadows, motion, and the shared controls. Every value here comes from the
//  brand guide's palette.json and chapters 03–07; screens use these tokens
//  instead of their own values so the app stays one system.
//
//  The interface is quiet and cool: slate neutrals with Igloo Blue as the
//  one accent — the main button, the selected thing, links, the focus ring
//  and switched-on controls — and night, a deep indigo, where a surface is
//  dark on purpose. Color is kept for meaning: status (green, amber, red)
//  and the Elf's orange pen on the user's screen.
//
//  Colors follow the system's appearance (brand decision 25): each token is a
//  dynamic color with a light and a dark value, resolved by SwiftUI against
//  the view's color scheme, so `.environment(\.colorScheme, .dark)` gives a
//  view the dark values even when the Mac is in light appearance.
//

import SwiftUI
import AppKit
import CoreText

// MARK: - Design System Namespace

/// The top-level namespace for all design system tokens.
/// Usage: `DS.Colors.background`, `DS.Typography.body`, `DS.CornerRadius.card`, etc.
enum DS {

    // MARK: - Color Tokens

    enum Colors {

        // ── Page and surfaces ────────────────────────────────────────
        // Cool slate neutrals, light and dark: a faint blue cast so the page
        // belongs to Igloo Blue rather than sitting beside it.

        /// The page background behind everything.
        static let background = Color(lightHex: "#F7F8FB", darkHex: "#0E131A")

        /// Cards, fields, popovers.
        static let surface1 = Color(lightHex: "#FFFFFF", darkHex: "#161C24")

        /// Quiet panels, table headers, inline code, the user's chat bubbles, the sidebar.
        static let surface2 = Color(lightHex: "#F1F4F9", darkHex: "#1C2430")

        // ── Borders ──────────────────────────────────────────────────

        /// Dividers and card outlines.
        static let borderSubtle = Color(lightHex: "#E2E8F0", darkHex: "#273140")

        /// Field outlines and secondary buttons.
        static let borderStrong = Color(lightHex: "#CBD5E1", darkHex: "#34404F")

        // ── Text ─────────────────────────────────────────────────────
        // Each reaches 4.5 to 1 on the page, cards and quiet panels in both
        // appearances (`BrandContrastTests`).

        /// Primary text — body text, titles, headings.
        static let textPrimary = Color(lightHex: "#0F172A", darkHex: "#E6EBF2")

        /// Secondary text — descriptions and supporting lines.
        static let textSecondary = Color(lightHex: "#4B5A6E", darkHex: "#A6B2C2")

        /// Captions, placeholders, small labels, timestamps.
        static let textTertiary = Color(lightHex: "#5B6B80", darkHex: "#8593A6")

        /// Text on the accent fill and on night or status fills: white in both
        /// appearances, because the accent fill is the same blue in both.
        static let textOnAccent = Color(lightHex: "#FFFFFF", darkHex: "#FFFFFF")

        // ── Igloo Blue ───────────────────────────────────────────────
        // The brand's blue (the full scale is in the brand guide's
        // palette.json). Blue means one of five things: the one main button,
        // the selected item, a link, the focus ring or a switched-on control,
        // and "working". The blue outside those: the main Elf's avatar, the
        // welcome ground, the usage chart's first series and the limit meter
        // under its limit, the user's own ink, the tutorial's current-step
        // bar, and the Support sheet's icon tiles and recommended row.

        static let igloo600 = Color(hex: "#0D66DA")

        // ── Accent ───────────────────────────────────────────────────

        /// Solid fill behind a white label: the primary button, the send
        /// button, a switched-on control. The same blue in both appearances.
        static let accent = Color(lightHex: "#0D66DA", darkHex: "#0D66DA")

        /// Hover and pressed fill for the primary button.
        static let accentHover = Color(lightHex: "#0C53C9", darkHex: "#0C53C9")

        /// Blue as text, an icon or a 1 pt outline: links, selected labels.
        /// Lighter in dark so it still reads on the dark surfaces.
        static let accentText = Color(lightHex: "#0D66DA", darkHex: "#4C90EA")

        /// Accent text on hover.
        static let accentTextHover = Color(lightHex: "#0C53C9", darkHex: "#84B4F3")

        /// The selected row and soft badges.
        static let accentSubtle = Color(lightHex: "#EEF5FE", darkHex: "#0A1D45")

        /// Text on the soft accent surface.
        static let accentSubtleText = Color(lightHex: "#0A3F9A", darkHex: "#B5D2F9")

        /// Accents on a dark surface such as the status pill.
        static let accentOnDark = Color(lightHex: "#84B4F3", darkHex: "#84B4F3")

        /// The one focus ring, on the page and on cards.
        static let focusRing = Color(lightHex: "#1F74E3", darkHex: "#84B4F3")

        /// The focus ring on a filled control, where a blue ring would vanish
        /// into the blue.
        static let focusRingOnColor = Color(lightHex: "#FFFFFF", darkHex: "#FFFFFF")

        /// Native toggles, pickers and progress: the accent, so a switched-on
        /// control is the brand's blue in both appearances.
        static let controlTint = accent

        // ── Night ────────────────────────────────────────────────────
        // Night is the igloo's doorway: a deep indigo for the few places that
        // are dark on purpose, in both appearances.

        /// Tooltips, a dark banner, code blocks, the status pill.
        static let night = Color(hex: "#1F1E4A")

        /// Text on night.
        static let textOnNight = Color.white

        /// Quieter text on night: captions and hints.
        static let textOnNightMuted = Color.white.opacity(0.6)

        /// A hairline on night: dividers inside the status pill and tooltips.
        static let hairlineOnNight = Color.white.opacity(0.14)

        /// The fill of a keycap that sits on night. It is a fill, not a border,
        /// so it has its own name: `hairlineOnNight` is for lines, and the two
        /// may part ways without moving the keys.
        static let keycapFillOnNight = Color.white.opacity(0.14)

        // ── Welcome screen ───────────────────────────────────────────
        // The only place blue is a background: a gentle top-to-bottom
        // gradient behind the welcome screen.

        static let welcomeGroundTop = Color(lightHex: "#0D66DA", darkHex: "#0D66DA")
        static let welcomeGroundBottom = Color(lightHex: "#0C53C9", darkHex: "#0C53C9")

        // ── Tints over a surface ─────────────────────────────────────

        /// The ink of the current appearance — dark ink in light, white in dark.
        /// Used at low opacity for hover and selection washes that must work on
        /// both light and dark surfaces.
        static let contrastTint = Color(lightHex: "#0F172A", darkHex: "#FFFFFF")

        /// Hover fill on interactive rows and buttons.
        static let hoverWash = contrastTint.opacity(0.06)

        /// Pressed fill on interactive rows and buttons.
        static let pressedWash = contrastTint.opacity(0.10)

        // ── Sidebar ──────────────────────────────────────────────────
        // The sidebar has no colors of its own: it is the quiet panel with
        // the selected and hover looks the rest of the app uses.

        static let sidebar = surface2
        static let sidebarSelected = accentSubtle
        static let sidebarText = textPrimary
        static let sidebarTextMuted = textSecondary
        static let sidebarHover = hoverWash

        // ── Status ───────────────────────────────────────────────────
        // Green ended well · amber waits on a person · red ended badly ·
        // blue is happening now · grey needs nothing. The word is always shown.

        static let success = Color(lightHex: "#15803D", darkHex: "#4ADE80")
        static let successSoft = Color(lightHex: "#ECFDF3", darkHex: "#0F2A1B")
        static let successBorder = Color(lightHex: "#BBF7D0", darkHex: "#14532D")

        static let warning = Color(lightHex: "#B45309", darkHex: "#FBBF24")
        static let warningSoft = Color(lightHex: "#FFF7E6", darkHex: "#2E2208")
        static let warningBorder = Color(lightHex: "#FDE68A", darkHex: "#713F12")

        /// Danger text and icons (brand role `danger`).
        static let destructiveText = Color(lightHex: "#B91C1C", darkHex: "#F87171")
        /// Solid red — only to confirm a destructive action (brand role `dangerFill`).
        static let destructive = Color(lightHex: "#B91C1C", darkHex: "#B91C1C")
        static let destructiveHover = Color(lightHex: "#991B1B", darkHex: "#991B1B")
        static let destructiveSoft = Color(lightHex: "#FEF2F2", darkHex: "#2E1112")
        static let destructiveBorder = Color(lightHex: "#FECACA", darkHex: "#7F1D1D")

        /// Category tags only (brand roles `violet` / `indigo`).
        static let violet = Color(lightHex: "#5B4BC4", darkHex: "#B4A9F0")
        static let violetSoft = Color(lightHex: "#F1EFFC", darkHex: "#221C3D")

        // ── Chart series ─────────────────────────────────────────────
        // Only for the Usage and limits spend chart: one colour per provider, in this
        // fixed order (slot 1 is the biggest all-time spender), and a neutral
        // "Other" for the rest. Validated with the dataviz palette validator on the
        // card surfaces (#FFFFFF light, #161C24 dark): light has no fails (a
        // contrast warning for 2 and 4, so the chart has a legend, a hover readout
        // and the provider cards as its table), dark passes. Never for text,
        // status or anything but that chart's marks and their keys.

        static let chartSeries1 = Color(lightHex: "#257DE0", darkHex: "#338CED")
        static let chartSeries2 = Color(lightHex: "#00B894", darkHex: "#00A888")
        static let chartSeries3 = Color(lightHex: "#6A4CE2", darkHex: "#9887EF")
        static let chartSeries4 = Color(lightHex: "#EE7FAC", darkHex: "#E24D8B")
        static let chartSeriesOther = Color(lightHex: "#94A3B8", darkHex: "#64748B")

        // ── Reply chart cards ────────────────────────────────────────
        // A chart an Elf draws in a reply (`ReplyCardViews`). Blue keeps its
        // five meanings, so no series is blue (it would read as a link or a
        // selection), and none is orange (the Elf's pen). One series is drawn
        // in a neutral ink; two or more take these four slots in order, with
        // a legend. Validated with the dataviz palette validator on #FFFFFF
        // (light) and #161C24 (dark): every check passes in both. Never for
        // text, status or anything but those charts' marks and their keys.

        /// A chart with one series: its marks in a quiet slate ink.
        static let replyChartSingleSeries = Color(lightHex: "#475569", darkHex: "#94A3B8")
        static let replyChartSeries1 = Color(lightHex: "#00A88A", darkHex: "#00A888")
        static let replyChartSeries2 = Color(lightHex: "#6A4CE2", darkHex: "#9887EF")
        static let replyChartSeries3 = Color(lightHex: "#E0609A", darkHex: "#E24D8B")
        static let replyChartSeries4 = Color(lightHex: "#A08A1A", darkHex: "#B09E2A")

        // ── The Elf's pen ────────────────────────────────────────────

        /// Annotation Orange: only what an Elf draws on the screen, and the
        /// listening dot in the status pill, which follows the microphone.
        /// Never buttons, badges, warnings or decoration.
        static let annotate = Color(lightHex: "#EA580C", darkHex: "#FB923C")

        // ── Overlay (on the user's screen) ───────────────────────────

        /// The Elf's pen: the pointer, circles, arrows, highlights, notes and
        /// the listening dot on the user's screen. Annotation Orange — the
        /// one warm thing on screen, so the eye goes straight to it.
        static let elfPen = annotate
        /// The light outer edge every mark gets, so it reads on any
        /// background (orange content included).
        static let elfPenEdge = Color.white.opacity(0.9)
        /// The Elf's pen as a fill behind a white label. Darker than
        /// `annotate` so the white label reaches 5.2 to 1 (white on the pen's
        /// own orange is only 3.56 to 1).
        static let elfPenLabel = Color(lightHex: "#C2410C", darkHex: "#C2410C")
        /// The surface of a note the Elf draws on the user's screen: white in
        /// both appearances, because it sits over whatever is on the screen.
        static let overlayNoteSurface = Color(lightHex: "#FFFFFF", darkHex: "#FFFFFF")
        /// The text of that note.
        static let overlayNoteText = Color(lightHex: "#0F172A", darkHex: "#0F172A")
        /// The user's own ink while drawing with push-to-talk held: Igloo
        /// Blue 500, so it's never mistaken for the Elf's orange pen. Matches
        /// UserInkAppearance.inkCGColor, which is burned into the screenshot.
        static let overlayUserInk = Color(hex: "#1F74E3")

        // ── Avatars ──────────────────────────────────────────────────

        /// The main Elf's avatar, always: Igloo Blue 600, the app icon's and
        /// the brand's blue (`ElfAvatarAppearance.usesBrandBlue`).
        static let mainElfAvatarFill = igloo600

        /// The six fills side Elfs choose from, each readable with white
        /// initials. Fills only, never text colors.
        static let elfAvatarFills: [Color] = [
            Color(hex: "#0A3F9A"),  // Deep blue
            Color(hex: "#0F766E"),  // Teal
            Color(hex: "#6D5BD0"),  // Violet
            Color(hex: "#9A6B1F"),  // Amber
            Color(hex: "#B4505A"),  // Rose
            Color(hex: "#1F1E4A"),  // Night
        ]

        /// The one fill for people's (circular) avatars.
        static let personAvatarFill = Color(lightHex: "#1E293B", darkHex: "#334155")

        // ── Disabled State ───────────────────────────────────────────

        /// Disabled controls are the same control at half strength (brand 07).
        static let disabledOpacity: Double = 0.5
    }

    // MARK: - Typography

    /// Three families, each with one job: SF Pro — the Mac's own system
    /// font — for everything you read and press (it has optical sizes and
    /// tracking tuned for each point size, and matches the system's menus
    /// and controls), Fraunces for display headings of 24 pt and up, and
    /// JetBrains Mono for keys and code. The Mac app sits at the compact
    /// product density (14 pt body).
    enum Typography {

        // ── The scale ────────────────────────────────────────────────

        /// The only three sizes Fraunces is set at.
        enum DisplaySize {
            /// The welcome screen's title.
            static let welcome: CGFloat = 40
            /// A main view's title: Settings pages, onboarding's steps.
            static let mainViewTitle: CGFloat = 30
            /// An empty chat's heading.
            static let emptyState: CGFloat = 24
        }

        /// Card titles, dialog titles.
        static var headingMedium: Font { interface(size: 18, weight: .semibold) }
        /// Section headers, large button labels.
        static var headingSmall: Font { interface(size: 15, weight: .semibold) }

        /// Product interface text.
        static var body: Font { interface(size: 14, weight: .regular) }
        static var bodyMedium: Font { interface(size: 14, weight: .medium) }
        /// Metadata, timestamps, captions.
        static var small: Font { interface(size: 13, weight: .regular) }
        static var smallMedium: Font { interface(size: 13, weight: .medium) }
        /// Dense product panels only.
        static var micro: Font { interface(size: 11, weight: .regular) }
        static var nano: Font { interface(size: nanoSize, weight: .regular) }
        /// The smallest size the app sets text at; scaled-down pictures
        /// (a lesson's replay) keep their words at least this big.
        static let nanoSize: CGFloat = 10

        /// Section labels: 12 pt semibold in the interface font, sentence
        /// case. Pair with `.dsLabelStyle()`. Also an Elf's mark labels.
        static var label: Font { interface(size: labelSize, weight: .semibold) }
        static let labelSize: CGFloat = 12
        /// Code, commands, IDs and keys.
        static var code: Font { mono(size: 13, weight: .regular) }

        /// Letter-spacing of the label style: none.
        static let labelTracking: CGFloat = 0

        /// An SF Symbol set larger than text: the regular icon beside a
        /// control, or the hero icon at the head of a sheet.
        static func icon(_ iconSize: IconSize) -> Font {
            interface(size: iconSize.rawValue, weight: .regular)
        }

        // ── Families ─────────────────────────────────────────────────

        /// The interface font, SF Pro (the system font), at a fixed size and
        /// a weight. Nothing to bundle: it ships with macOS.
        static func interface(size: CGFloat, weight: Font.Weight = .regular) -> Font {
            Font.system(size: size, weight: weight)
        }

        /// JetBrains Mono at a size and weight (regular or medium).
        static func mono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
            BrandFonts.registerBundledFontsIfNeeded()
            return Font.custom(BrandFonts.monoPostScriptName(for: weight), fixedSize: size)
        }

        /// JetBrains Mono with ligatures and contextual alternates off, for text a
        /// person edits or copies character for character, where "<!--" must not
        /// be drawn as an arrow. Use `mono(size:)` everywhere else.
        static func literalMono(size: CGFloat) -> Font {
            Font(BrandFonts.literalMonoFont(size: size))
        }

        /// Fraunces at weight 430, soft (SOFT 100), never wonky, its optical size
        /// following the point size — the brand's display setting. Below 24 pt
        /// the soft serifs clog, so smaller sizes fall back to the interface
        /// font, semibold.
        static func fraunces(size: CGFloat) -> Font {
            guard size >= 24, displayHeadingsUseFraunces else { return interface(size: size, weight: .semibold) }
            BrandFonts.registerBundledFontsIfNeeded()
            if let frauncesFont = BrandFonts.frauncesDisplayFont(size: size) {
                return Font(frauncesFont)
            }
            return interface(size: size, weight: .semibold)
        }

        /// Letter-spacing for a Fraunces heading: -0.03em at every size. None
        /// when the heading is in the interface font instead.
        static func frauncesTracking(size: CGFloat) -> CGFloat {
            displayHeadingsUseFraunces ? size * -0.03 : 0
        }

        /// Fraunces draws only the Latin script. In an app language written
        /// in another script (Hindi's Devanagari) display headings use the
        /// interface font, semibold, which draws it whole and keeps its
        /// conjuncts apart from tight tracking.
        static var displayHeadingsUseFraunces: Bool {
            displayHeadingsUseFraunces(forLanguageIdentifier: Bundle.main.preferredLocalizations.first ?? "en")
        }

        /// Whether a language's own script is Latin, judged from its likely
        /// script ("hi" → hi-Deva-IN, "es" → es-Latn-ES, "sr-Latn" stays Latin).
        static func displayHeadingsUseFraunces(forLanguageIdentifier languageIdentifier: String) -> Bool {
            let likelyLanguage = Locale.Language(identifier: Locale.Language(identifier: languageIdentifier).maximalIdentifier)
            guard let scriptIdentifier = likelyLanguage.script?.identifier else { return true }
            return scriptIdentifier == "Latn"
        }
    }

    // MARK: - Icon sizes

    /// The two sizes an SF Symbol is set at when it is larger than text.
    enum IconSize: CGFloat {
        case regular = 16
        case hero = 32
    }

    // MARK: - Spacing

    /// The small set of spacing steps, repeated so edges line up.
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
    }

    // MARK: - The Elf's pen

    /// How an Elf's marks are drawn. Never a colour beside Annotation
    /// Orange: a mark stands out by weight (bold) or a dashed line.
    enum Pen {
        static let lineWidth: CGFloat = 2.5
        static let boldLineWidth: CGFloat = 4
        /// The light edge under the line, this much wider than it.
        static let edgeExtraWidth: CGFloat = 3
        static let dashPattern: [CGFloat] = [8, 7]
        /// A note card's orange edge, and a bold note's.
        static let noteEdgeWidth: CGFloat = 3
        static let boldNoteEdgeWidth: CGFloat = 6
    }

    // MARK: - Corner Radii

    /// The bigger the thing, the rounder. Always drawn with `.continuous`
    /// corners, which match the icon's squircle tile. A corner nested inside
    /// another uses the next step down.
    enum CornerRadius {
        /// Keycaps, tooltips, small inner elements.
        static let small: CGFloat = 6
        /// Buttons and fields; Elf avatars.
        static let medium: CGFloat = 8
        /// Cards.
        static let large: CGFloat = 12
        /// Cards (kept for older call sites; the same as `large`).
        static let extraLarge: CGFloat = 12
        /// Dialogs, sheets and floating panels.
        static let dialog: CGFloat = 16
        /// Pills, badges and people's avatars.
        static let pill: CGFloat = .infinity

        /// The rounded top of a chart's bar (Usage and limits): smaller than `small`, as the bars are at most 24 pt wide.
        static let chartBarCap: CGFloat = 4
        /// A chart's colour key, the small square beside a series' name.
        static let chartSwatch: CGFloat = 2

        /// Card radius, named for what it's for.
        static let card: CGFloat = large
        /// Button and field radius, named for what it's for.
        static let control: CGFloat = medium
    }

    // MARK: - Shadows

    /// Shadows lean toward night in light appearance (pure black looks dirty
    /// next to the igloo's lavender) and are black and stronger in dark, where
    /// a tint wouldn't show. Things that sit are flat; only things that float
    /// get depth.
    enum ShadowLevel {
        /// Cards and buttons at rest — rarely needed.
        case small
        /// Menus, dropdowns.
        case medium
        /// Popovers, floating notes, the notepad.
        case large
        /// Dialogs.
        case extraLarge

        var verticalOffset: CGFloat {
            switch self {
            case .small: return 1
            case .medium: return 4
            case .large: return 8
            case .extraLarge: return 16
            }
        }

        /// CSS blur is roughly twice SwiftUI's shadow radius.
        var radius: CGFloat {
            switch self {
            case .small: return 1
            case .medium: return 6
            case .large: return 12
            case .extraLarge: return 20
            }
        }

        func color(for colorScheme: ColorScheme) -> Color {
            switch (self, colorScheme) {
            case (.small, .dark): return Color.black.opacity(0.30)
            case (.medium, .dark): return Color.black.opacity(0.35)
            case (.large, .dark): return Color.black.opacity(0.40)
            case (.extraLarge, .dark): return Color.black.opacity(0.50)
            case (.small, _): return Colors.night.opacity(0.06)
            case (.medium, _): return Colors.night.opacity(0.08)
            case (.large, _): return Colors.night.opacity(0.10)
            case (.extraLarge, _): return Colors.night.opacity(0.14)
            }
        }
    }

    /// Shadows for what elfhub draws on the person's screen. Black in both
    /// appearances: the ground is whatever is on their screen, not elfhub's
    /// page, so neither the night tint nor the appearance applies.
    enum OverlayShadowLevel {
        /// The Elf's marks: the pointer, its label, outlines and drawn shapes.
        case mark
        /// Floating panels on the screen: the status pill, captions, a note.
        case panel

        var opacity: Double {
            switch self {
            case .mark: return 0.25
            case .panel: return 0.3
            }
        }

        var radius: CGFloat {
            switch self {
            case .mark: return 3
            case .panel: return 10
            }
        }

        var verticalOffset: CGFloat {
            switch self {
            case .mark: return 1
            case .panel: return 4
            }
        }
    }

    // MARK: - Motion

    /// One calm hand: one easing, three speeds, and the few fixed timings of
    /// a spinner, the pointer's pulse and an audio meter. Nothing fades or
    /// slides in by itself. Reduce Motion is respected everywhere — when it's
    /// on, nothing moves; colour changes stay.
    enum Motion {
        /// Hover, focus, tooltips.
        static let fastDuration: Double = 0.12
        /// Buttons, menus, tabs.
        static let baseDuration: Double = 0.2
        /// Things entering: panels, dialogs.
        static let slowDuration: Double = 0.4

        /// The brand easing, cubic-bezier(0.2, 0.8, 0.2, 1): a quick start
        /// and a soft landing.
        static func easing(duration: Double) -> SwiftUI.Animation {
            .timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
        }

        static var fast: SwiftUI.Animation { easing(duration: fastDuration) }
        static var base: SwiftUI.Animation { easing(duration: baseDuration) }
        static var slow: SwiftUI.Animation { easing(duration: slowDuration) }

        /// The welcome screen's one arrival (the only thing in the app that
        /// moves in by itself): cubic-bezier(0.23, 1, 0.32, 1), a longer and
        /// softer landing than the everyday easing, after `delay` seconds.
        static func arrival(duration: Double, delay: Double) -> SwiftUI.Animation {
            .timingCurve(0.23, 1, 0.32, 1, duration: duration).delay(delay)
        }

        /// A state spinner: one turn every 0.8 s, at an even speed, for as
        /// long as the work goes on.
        static var spinnerRotation: SwiftUI.Animation {
            .linear(duration: 0.8).repeatForever(autoreverses: false)
        }

        /// The pointer's one pulse when it lands on what an Elf points at:
        /// ease-out over 1 s, once.
        static var pointerPulse: SwiftUI.Animation { .easeOut(duration: 1) }

        /// A live audio level meter: an even 0.08 s, quick enough to follow
        /// the voice without jitter.
        static var audioLevel: SwiftUI.Animation { .linear(duration: 0.08) }

        /// The animation to use, or none when the user asked for reduced motion.
        static func animation(_ animation: SwiftUI.Animation, reduceMotion: Bool) -> SwiftUI.Animation? {
            reduceMotion ? nil : animation
        }

        /// How much a button shrinks while pressed: to 98%, or not at all
        /// when the user asked for reduced motion.
        static func pressScale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
            isPressed && !reduceMotion ? 0.98 : 1
        }
    }

}

// MARK: - Bundled fonts

/// Registers the bundled brand fonts with this process and knows their
/// PostScript names. Registration is idempotent and happens the first time
/// any typography token is read, so every view gets the fonts without the
/// app delegate having to remember to call anything first.
enum BrandFonts {

    /// Fraunces' variation axes, as their four-character tags read as integers.
    private static let opticalSizeAxisIdentifier = 0x6F70737A  // 'opsz'
    private static let weightAxisIdentifier = 0x77676874       // 'wght'
    private static let softnessAxisIdentifier = 0x534F4654     // 'SOFT'
    private static let wonkyAxisIdentifier = 0x574F4E4B        // 'WONK'

    /// The brand's Fraunces weight.
    static let frauncesDisplayWeight: CGFloat = 430

    /// The brand's Fraunces softness: the soft setting, with rounder serifs.
    static let frauncesDisplaySoftness: CGFloat = 100

    /// Whether every bundled font file was found and registered.
    private(set) static var didRegisterAllBundledFonts = false

    private static let registrationResult: Bool = {
        let bundle = Bundle(for: BrandFontsBundleToken.self)
        let fontFileURLs = bundledFontFileURLs(in: bundle)
        var registeredEveryFile = !fontFileURLs.isEmpty
        for fontFileURL in fontFileURLs {
            var registrationError: Unmanaged<CFError>?
            let didRegister = CTFontManagerRegisterFontsForURL(fontFileURL as CFURL, .process, &registrationError)
            if !didRegister {
                // Already registered (for example by a test host) is fine; the
                // fonts are available either way.
                let alreadyRegisteredErrorCode = CTFontManagerError.alreadyRegistered.rawValue
                let errorCode = registrationError.map { CFErrorGetCode($0.takeRetainedValue()) }
                if errorCode != alreadyRegisteredErrorCode {
                    registeredEveryFile = false
                }
            }
        }
        didRegisterAllBundledFonts = registeredEveryFile
        return registeredEveryFile
    }()

    static func registerBundledFontsIfNeeded() {
        _ = registrationResult
    }

    /// The bundled .ttf files, whether the build copied them flat into
    /// Resources or kept their Fonts/ folder.
    static func bundledFontFileURLs(in bundle: Bundle) -> [URL] {
        let flatFontURLs = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        let folderFontURLs = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        let allFontURLs = flatFontURLs + folderFontURLs
        var seenFileNames = Set<String>()
        return allFontURLs.filter { fontURL in
            seenFileNames.insert(fontURL.lastPathComponent).inserted
        }
    }

    static func monoPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium, .semibold, .bold, .heavy, .black: return "JetBrainsMono-Medium"
        default: return "JetBrainsMono-Regular"
        }
    }

    /// JetBrains Mono (regular) with contextual alternates switched off, so
    /// every character is drawn as itself. For text a person edits or copies
    /// character for character, where "<!--" must not be drawn as an arrow or
    /// a comment mark. All of this font's ligatures are contextual alternates
    /// (it has no separate ligature feature), so this one switch turns them
    /// all off. The feature is set at runtime, so the bundled file stays the
    /// unmodified upstream release. Falls back to the system's fixed-pitch
    /// font when the bundled one isn't registered.
    static func literalMonoFont(size: CGFloat) -> CTFont {
        registerBundledFontsIfNeeded()
        let featureSettings: [[CFString: Int]] = [
            [kCTFontFeatureTypeIdentifierKey: kContextualAlternatesType, kCTFontFeatureSelectorIdentifierKey: kContextualAlternatesOffSelector],
        ]
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: monoPostScriptName(for: .regular),
            kCTFontFeatureSettingsAttribute: featureSettings,
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        // CoreText falls back to another family when the name isn't
        // registered; only return the font when it really is JetBrains Mono.
        let isJetBrainsMono = (CTFontCopyFamilyName(font) as String) == "JetBrains Mono"
        guard isJetBrainsMono else {
            return CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) ?? font
        }
        return font
    }

    /// Fraunces set the brand's way. The variation is applied at runtime
    /// rather than baked into a modified font file, so the bundled file stays
    /// the unmodified upstream release.
    static func frauncesDisplayFont(size: CGFloat) -> CTFont? {
        let opticalSize = min(max(size, 9), 144)
        let variation: [Int: CGFloat] = [
            weightAxisIdentifier: frauncesDisplayWeight,
            softnessAxisIdentifier: frauncesDisplaySoftness,
            wonkyAxisIdentifier: 0,
            opticalSizeAxisIdentifier: opticalSize,
        ]
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: "Fraunces-Regular",
            kCTFontVariationAttribute: variation as CFDictionary,
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        // CoreText falls back to another family when the name isn't
        // registered; only return the font when it really is Fraunces.
        let familyName = CTFontCopyFamilyName(font) as String
        return familyName == "Fraunces" ? font : nil
    }
}

/// Anchors `Bundle(for:)` to the app's bundle, which holds the fonts.
private final class BrandFontsBundleToken {}

// MARK: - Text styles

extension View {
    /// The label style: 12 pt semibold in the interface font, sentence case,
    /// no extra tracking. For section markers, status badges and short facts.
    func dsLabelStyle() -> some View {
        self
            .font(DS.Typography.label)
            .tracking(DS.Typography.labelTracking)
    }

    /// A Fraunces display heading with the brand's tight tracking (the
    /// interface font in a language Fraunces can't draw).
    func dsDisplayHeading(size: CGFloat) -> some View {
        self
            .font(DS.Typography.fraunces(size: size))
            .tracking(DS.Typography.frauncesTracking(size: size))
    }

    /// A shadow at one of the brand's levels, tinted for the current appearance.
    func dsShadow(_ shadowLevel: DS.ShadowLevel) -> some View {
        modifier(DSShadowModifier(shadowLevel: shadowLevel))
    }

    /// A shadow for something drawn on the person's screen: black, the same
    /// in light and dark.
    func dsOverlayShadow(_ overlayShadowLevel: DS.OverlayShadowLevel) -> some View {
        shadow(
            color: Color.black.opacity(overlayShadowLevel.opacity),
            radius: overlayShadowLevel.radius,
            x: 0,
            y: overlayShadowLevel.verticalOffset
        )
    }

    /// The brand card: surface fill, 1 pt hairline border, 12 pt continuous
    /// corners, 16 pt padding, no shadow at rest.
    func dsCard(padding: CGFloat = DS.Spacing.lg) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
            )
    }
}

private struct DSShadowModifier: ViewModifier {
    let shadowLevel: DS.ShadowLevel
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.shadow(
            color: shadowLevel.color(for: colorScheme),
            radius: shadowLevel.radius,
            x: 0,
            y: shadowLevel.verticalOffset
        )
    }
}

// MARK: - Button Styles
//
// Flat, rounded, quiet (brand chapter 07). One blue button per view. A button
// changes only its colour on hover; a press shrinks it to 98%, eased over the
// brand's fast timing (not at all under Reduce Motion). Keyboard focus keeps
// the system's own ring on every button, so focus can never go missing; the
// two kinds that sit on blue or night add a white ring of their own, where
// the system's blue would be hard to see. Buttons never take status
// colors: approve is primary, deny is secondary, and solid red is only for
// confirming something destructive. The first click toward something
// destructive (a "Delete all…" that opens a confirmation) is a secondary
// button with a red label, set apart from the neutral buttons beside it.

/// The kinds of button the brand defines.
enum DSButtonKind {
    /// Solid Igloo Blue, white label — the one main action in a view.
    case primary
    /// Surface fill, strong border, ink label — other actions.
    case secondary
    /// No fill, muted label — low-emphasis actions, toolbars.
    case ghost
    /// Solid red, white label — only to confirm a destructive action.
    case danger
    /// Secondary button with a red label — the first click toward a
    /// destructive action, which then asks to confirm.
    case destructiveSecondary
    /// White fill, night label — only on a night or blue background.
    case inverted
    /// No fill, white label, a 1 pt white outline — the quieter button beside
    /// an inverted one, on a night or blue background.
    case invertedOutline

    /// The colour a focus ring around a button of this kind must be: white on
    /// the kinds that sit on blue or night, where a blue ring would vanish
    /// into the ground, the brand's focus blue everywhere else.
    var focusRingColor: Color {
        switch self {
        case .inverted, .invertedOutline: return DS.Colors.focusRingOnColor
        case .primary, .secondary, .ghost, .danger, .destructiveSecondary: return DS.Colors.focusRing
        }
    }

    /// Whether the button draws a focus ring of its own on top of the system's.
    /// Only the kinds on blue or night do: the system ring is blue, which is
    /// hard to see there, so they add `focusRingColor` (white). Every other
    /// kind keeps the system ring alone, so keyboard focus is always visible
    /// even if the app's own ring were ever to fail to draw.
    var drawsOwnFocusRing: Bool {
        switch self {
        case .inverted, .invertedOutline: return true
        case .primary, .secondary, .ghost, .danger, .destructiveSecondary: return false
        }
    }
}

/// The brand's button sizes: 32 pt tall by default, 28 pt small.
enum DSButtonSize {
    case regular
    case small

    var height: CGFloat {
        switch self {
        case .regular: return 32
        case .small: return 28
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: return 14
        case .small: return 12
        }
    }

    var labelFont: Font {
        switch self {
        case .regular: return DS.Typography.interface(size: 14, weight: .medium)
        case .small: return DS.Typography.interface(size: 13, weight: .medium)
        }
    }
}

/// One button style for every brand button kind.
struct DSButtonStyle: ButtonStyle {
    var kind: DSButtonKind
    var size: DSButtonSize = .regular
    var isFullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        DSButtonBody(configuration: configuration, kind: kind, size: size, isFullWidth: isFullWidth)
    }
}

private struct DSButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: DSButtonKind
    let size: DSButtonSize
    let isFullWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    /// Whether this button has keyboard focus, read inside the style's body
    /// view (macOS 14 and later). Only used for the white ring of the kinds
    /// on blue or night; every kind keeps the system's ring either way.
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let isHighlighted = isEnabled && (isHovered || configuration.isPressed)
        configuration.label
            .font(size.labelFont)
            .lineLimit(1)
            .foregroundColor(labelColor(isHighlighted: isHighlighted))
            .padding(.horizontal, size.horizontalPadding)
            .frame(minHeight: size.height)
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(fillColor(isHighlighted: isHighlighted))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: hasBorder ? 1 : 0)
            )
            // The system's focus ring stays on every button. On blue or night it
            // is blue on blue, so those kinds add a white ring over it: 2 pt
            // thick, 2 pt outside the button, its corners 2 pt rounder.
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control + 2, style: .continuous)
                    .strokeBorder(kind.focusRingColor, lineWidth: 2)
                    .padding(-4)
                    .opacity(kind.drawsOwnFocusRing && isFocused ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous))
            .scaleEffect(DS.Motion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion))
            .opacity(isEnabled ? 1 : DS.Colors.disabledOpacity)
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: isHighlighted)
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { hovering in isHovered = hovering }
            .pointerCursor(isEnabled: isEnabled)
    }

    private func fillColor(isHighlighted: Bool) -> Color {
        switch kind {
        case .primary: return isHighlighted ? DS.Colors.accentHover : DS.Colors.accent
        case .secondary: return isHighlighted ? DS.Colors.surface2 : DS.Colors.surface1
        case .destructiveSecondary: return isHighlighted ? DS.Colors.destructiveSoft : DS.Colors.surface1
        case .ghost: return isHighlighted ? DS.Colors.surface2 : Color.clear
        case .danger: return isHighlighted ? DS.Colors.destructiveHover : DS.Colors.destructive
        case .inverted: return isHighlighted ? Color.white.opacity(0.9) : Color.white
        // White at 8% behind the label while hovered or pressed, nothing at rest.
        case .invertedOutline: return isHighlighted ? DS.Colors.textOnNight.opacity(0.08) : Color.clear
        }
    }

    private func labelColor(isHighlighted: Bool) -> Color {
        switch kind {
        case .primary, .danger: return DS.Colors.textOnAccent
        case .secondary: return DS.Colors.textPrimary
        case .destructiveSecondary: return DS.Colors.destructiveText
        case .ghost: return isHighlighted ? DS.Colors.textPrimary : DS.Colors.textSecondary
        case .inverted: return DS.Colors.night
        case .invertedOutline: return DS.Colors.textOnNight
        }
    }

    private var hasBorder: Bool {
        kind == .secondary || kind == .destructiveSecondary || kind == .invertedOutline
    }

    private var borderColor: Color {
        switch kind {
        case .secondary, .destructiveSecondary: return DS.Colors.borderStrong
        // The 1 pt outline: white at 40%.
        case .invertedOutline: return DS.Colors.textOnNight.opacity(0.4)
        case .primary, .ghost, .danger, .inverted: return Color.clear
        }
    }
}

/// Icon-only button — a ghost button sized to its icon, with a night
/// tooltip. Used for close buttons, send, and small toolbar actions.
struct DSIconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var isDestructiveOnHover: Bool = false
    var tooltipText: String? = nil

    /// Controls horizontal alignment of the tooltip relative to the button.
    /// Use `.leading` for buttons near the left edge of the window (tooltip extends right),
    /// `.trailing` for buttons near the right edge (tooltip extends left),
    /// and `.center` for buttons in the middle.
    var tooltipAlignment: Alignment = .center

    func makeBody(configuration: Configuration) -> some View {
        DSIconButtonBody(
            configuration: configuration,
            size: size,
            isDestructiveOnHover: isDestructiveOnHover,
            tooltipText: tooltipText,
            tooltipAlignment: tooltipAlignment
        )
    }
}

private struct DSIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let isDestructiveOnHover: Bool
    let tooltipText: String?
    let tooltipAlignment: Alignment

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isTooltipVisible = false
    @State private var tooltipShowWorkItem: DispatchWorkItem? = nil

    var body: some View {
        let isHighlighted = isEnabled && (isHovered || configuration.isPressed)
        configuration.label
            .font(DS.Typography.interface(size: size * 0.5, weight: .medium))
            .foregroundColor(iconColor(isHighlighted: isHighlighted))
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(backgroundColor(isHighlighted: isHighlighted))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                            .fill(pressedWashColor(isHighlighted: isHighlighted))
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous))
            .scaleEffect(DS.Motion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion))
            .opacity(isEnabled ? 1 : DS.Colors.disabledOpacity)
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: isHighlighted)
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: configuration.isPressed)
            .pointerCursor(isEnabled: isEnabled)
            .onHover { hovering in
                isHovered = hovering
                // Show the tooltip after a delay (like native tooltips), hide immediately.
                tooltipShowWorkItem?.cancel()
                if hovering {
                    let workItem = DispatchWorkItem {
                        withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
                            isTooltipVisible = true
                        }
                    }
                    tooltipShowWorkItem = workItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: workItem)
                } else {
                    isTooltipVisible = false
                }
            }
            // The tooltip sits above the button; it never takes hover or clicks.
            .overlay(
                Group {
                    if isTooltipVisible, let tooltipText, !tooltipText.isEmpty {
                        DSTooltipLabel(text: tooltipText)
                            .fixedSize()
                            .offset(y: -(size / 2 + 20))
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                },
                alignment: tooltipAlignment
            )
    }

    private func iconColor(isHighlighted: Bool) -> Color {
        if isDestructiveOnHover && isHighlighted {
            return DS.Colors.destructiveText
        }
        return isHighlighted ? DS.Colors.textPrimary : DS.Colors.textSecondary
    }

    private func backgroundColor(isHighlighted: Bool) -> Color {
        guard isHighlighted else { return Color.clear }
        if isDestructiveOnHover {
            return DS.Colors.destructiveSoft
        }
        return DS.Colors.surface2
    }

    /// Pressing darkens the quiet panel's fill with the pressed wash drawn on
    /// top of it, so the step past hover works on light and dark surfaces.
    private func pressedWashColor(isHighlighted: Bool) -> Color {
        guard isHighlighted, !isDestructiveOnHover, configuration.isPressed else { return Color.clear }
        return DS.Colors.pressedWash
    }
}

/// The brand tooltip: night background, white text, 6 pt corners, no arrow,
/// 13 pt type, at most 240 pt wide (longer words wrap). The same in light and
/// dark.
struct DSTooltipLabel: View {
    /// The widest a tooltip grows before its words wrap.
    static let maximumWidth: CGFloat = 240

    let text: String

    var body: some View {
        DSWidthLimitedLayout(maximumWidth: Self.maximumWidth) {
            Text(text)
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textOnNight)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .fill(DS.Colors.night)
        )
        .dsShadow(.medium)
    }
}

/// Offers its one child no more than `maximumWidth`, even when the parent
/// offers no width at all. A tooltip sits in an overlay and is fitted to its
/// content (`fixedSize()`), which offers none, so a plain `frame(maxWidth:)`
/// would let a long line run on instead of wrapping at the limit.
private struct DSWidthLimitedLayout: Layout {
    let maximumWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let onlySubview = subviews.first else { return .zero }
        return onlySubview.sizeThatFits(limitedProposal(from: proposal))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let onlySubview = subviews.first else { return }
        onlySubview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }

    private func limitedProposal(from proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? maximumWidth, maximumWidth), height: proposal.height)
    }
}

// MARK: - Convenience View Extensions

extension View {
    /// The one main action in a view: solid Igloo Blue.
    func dsPrimaryButtonStyle(isFullWidth: Bool = false, size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .primary, size: size, isFullWidth: isFullWidth))
    }

    /// Other actions: surface fill with a strong border.
    func dsSecondaryButtonStyle(isFullWidth: Bool = false, size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .secondary, size: size, isFullWidth: isFullWidth))
    }

    /// Low-emphasis actions and toolbars: no fill until hovered.
    func dsGhostButtonStyle(size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .ghost, size: size))
    }

    /// Only to confirm a destructive action, never as a first click.
    func dsDangerButtonStyle(size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .danger, size: size))
    }

    /// The first click toward something destructive ("Delete all chats…"),
    /// which then asks to confirm with a danger button.
    func dsDestructiveSecondaryButtonStyle(size: DSButtonSize = .small) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .destructiveSecondary, size: size))
    }

    /// Only on a night or blue background.
    func dsInvertedButtonStyle(size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .inverted, size: size))
    }

    /// The quieter button beside an inverted one, on a night or blue
    /// background: a white outline, no fill.
    func dsInvertedOutlineButtonStyle(size: DSButtonSize = .regular) -> some View {
        self.buttonStyle(DSButtonStyle(kind: .invertedOutline, size: size))
    }

    /// The icon-only button. `tooltipAlignment` controls where the tooltip
    /// sits horizontally: `.leading` for left-edge buttons, `.trailing` for
    /// right-edge buttons, `.center` for the middle.
    ///
    /// A button with no words needs a name for VoiceOver, so when a tooltip is
    /// given it is also the button's accessibility label.
    @ViewBuilder
    func dsIconButtonStyle(size: CGFloat = 28, isDestructiveOnHover: Bool = false, tooltip: String? = nil, tooltipAlignment: Alignment = .center) -> some View {
        let iconButton = self.buttonStyle(DSIconButtonStyle(size: size, isDestructiveOnHover: isDestructiveOnHover, tooltipText: tooltip, tooltipAlignment: tooltipAlignment))
        if let tooltip, !tooltip.isEmpty {
            iconButton.accessibilityLabel(tooltip)
        } else {
            iconButton
        }
    }

    /// Attaches the shared pointing-hand cursor treatment used across interactive controls.
    /// Disabled controls can opt out so they keep the default arrow cursor.
    func pointerCursor(isEnabled: Bool = true) -> some View {
        self.overlay {
            if isEnabled {
                PointerCursorView()
            }
        }
    }
}

// MARK: - Text field

/// What a field looks like in each state, kept apart from the views so the
/// choices can be checked on their own.
enum DSFieldChrome {
    /// A field is 32 pt tall, or 38 when it is the one the view is about.
    static func height(isProminent: Bool) -> CGFloat {
        isProminent ? 38 : 32
    }

    /// 1 pt: red with an error, blue while focused, otherwise the strong border.
    static func borderColor(isFocused: Bool, hasError: Bool) -> Color {
        if hasError { return DS.Colors.destructiveText }
        if isFocused { return DS.Colors.accentText }
        return DS.Colors.borderStrong
    }

    /// The 3 pt ring around a focused field, at 25%: the colour of its border,
    /// so an error stays red while it is being typed into. None when the field
    /// is not focused.
    static func focusRingColor(isFocused: Bool, hasError: Bool) -> Color? {
        guard isFocused else { return nil }
        let borderColor = borderColor(isFocused: isFocused, hasError: hasError)
        return borderColor.opacity(0.25)
    }

    /// What is typed in a field: the primary text colour, the quiet one while it is disabled.
    static func typedTextColor(isEnabled: Bool) -> Color {
        isEnabled ? DS.Colors.textPrimary : DS.Colors.textTertiary
    }

    /// The example drawn in an empty field: the tertiary text colour, plainly
    /// lighter than what is typed.
    static var promptColor: Color {
        DS.Colors.textTertiary
    }

    /// A one-line field has its text centred in its fixed height. A field that
    /// wraps over several lines takes the same room above and below them
    /// instead, so one line of it is as tall as a one-line field.
    static func verticalPadding(isMultiline: Bool) -> CGFloat {
        isMultiline ? 7 : 0
    }
}

/// The brand field's look, for a `TextField` or `SecureField`: plain style,
/// body type, 10 pt side padding, 32 pt tall (38 when prominent), surface
/// fill, 1 pt strong border, 8 pt corners. Focused, the border turns blue and
/// a 3 pt soft ring surrounds it; with an error the border is red. A field
/// that wraps over several lines is 32 pt at least and grows with them.
///
/// The modifier binds the field's focus itself, to the caller's own focus
/// state when one is given (so a caller that reads or sets the field's focus
/// keeps doing so) and to its own otherwise. A caller must not also apply
/// `.focused(...)` to the same field: two bindings on one view is not
/// something SwiftUI settles.
private struct DSFieldChromeModifier: ViewModifier {
    let isProminent: Bool
    let hasError: Bool
    let isMultiline: Bool
    let hasSearchGlyph: Bool
    let callersFocusState: FocusState<Bool>.Binding?

    @FocusState private var ownFocusState: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focusStateBinding: FocusState<Bool>.Binding {
        callersFocusState ?? $ownFocusState
    }

    private var isFocused: Bool {
        focusStateBinding.wrappedValue
    }

    /// The field's text, with the magnifier before it when this is a search field.
    @ViewBuilder
    private func fieldWithItsGlyph(_ styledField: some View) -> some View {
        if hasSearchGlyph {
            HStack(spacing: 6) {
                // Decorative: the field's own title names it for VoiceOver.
                Image(systemName: "magnifyingglass")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DSFieldChrome.promptColor)
                    .accessibilityHidden(true)
                styledField
            }
        } else {
            styledField
        }
    }

    func body(content: Content) -> some View {
        let fieldHeight = DSFieldChrome.height(isProminent: isProminent)
        let styledField = content
            .textFieldStyle(.plain)
            .font(DS.Typography.body)
            .foregroundColor(DSFieldChrome.typedTextColor(isEnabled: isEnabled))
            .focused(focusStateBinding)
        return fieldWithItsGlyph(styledField)
            .padding(.horizontal, 10)
            .padding(.vertical, DSFieldChrome.verticalPadding(isMultiline: isMultiline))
            .frame(minHeight: fieldHeight, maxHeight: isMultiline ? nil : fieldHeight)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isEnabled ? DS.Colors.surface1 : DS.Colors.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .strokeBorder(DSFieldChrome.borderColor(isFocused: isFocused, hasError: hasError), lineWidth: 1)
            )
            // The ring sits just outside the border: 3 pt thick, its corners 3 pt rounder.
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control + 3, style: .continuous)
                    .strokeBorder(
                        DSFieldChrome.focusRingColor(isFocused: isFocused, hasError: hasError) ?? Color.clear,
                        lineWidth: 3
                    )
                    .padding(-3)
                    .allowsHitTesting(false)
            )
            .overlay(IBeamCursorView())
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: isFocused)
    }
}

extension View {
    /// The brand field's chrome for a `TextField` or `SecureField`. Use it on
    /// a field that needs more than `DSTextField` gives (no label above it, a
    /// secure field, its own submit handling). Pass `focusState` when the
    /// caller reads or sets the field's focus, in place of `.focused(...)`.
    /// Pass `isMultiline` for a `TextField(axis: .vertical)`. Pass
    /// `hasSearchGlyph` for a search field: it takes no label above it and is
    /// named by a magnifier before its text and by its accessibility label.
    func dsFieldChrome(
        isProminent: Bool = false,
        hasError: Bool = false,
        isMultiline: Bool = false,
        hasSearchGlyph: Bool = false,
        focusState: FocusState<Bool>.Binding? = nil
    ) -> some View {
        modifier(DSFieldChromeModifier(
            isProminent: isProminent,
            hasError: hasError,
            isMultiline: isMultiline,
            hasSearchGlyph: hasSearchGlyph,
            callersFocusState: focusState
        ))
    }
}

extension DS {
    /// The `prompt:` of every `TextField` and `SecureField`: nothing. A field
    /// with no prompt at all draws its title inside itself, as a name and as
    /// dark as typed text, so every field passes this instead. An example of
    /// what to type is drawn by `dsFieldExample(_:isShown:isMultiline:)`.
    static let noFieldPrompt = Text(verbatim: "")
}

extension View {
    /// Draws an example of what to type inside an empty field, in the tertiary
    /// colour, so it never reads as typed text. Put it straight on the
    /// `TextField`, before its font, so the example takes the field's font and
    /// starts where typed words would. Pass `isShown` as "the field's text is
    /// empty", and `isMultiline` for a `TextField(axis: .vertical)`.
    ///
    /// Not the field's own `prompt:`: macOS 26 and earlier draw a prompt in
    /// the system's placeholder grey whatever colour it carries (in dark mode
    /// nearly as strong as typed text, so an empty field looked filled in);
    /// only macOS 27 honours the prompt's colour. Drawn here, the example has
    /// the brand's colour on every macOS. It is shown verbatim (an address
    /// stays plain text, never a link), never takes a click, and is hidden from
    /// VoiceOver, which names the field by its title. A secret's field shows
    /// no example.
    func dsFieldExample(_ exampleText: String?, isShown: Bool, isMultiline: Bool = false) -> some View {
        overlay(alignment: isMultiline ? .topLeading : .leading) {
            if let exampleText, isShown {
                Text(verbatim: exampleText)
                    .foregroundColor(DSFieldChrome.promptColor)
                    .lineLimit(isMultiline ? nil : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A field's label (chapter 07): 13 pt medium in the muted text colour.
struct DSFieldLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(DS.Typography.smallMedium)
            .foregroundColor(DS.Colors.textSecondary)
    }
}

/// A field, or a row that starts with one, under its label 6 pt away.
struct DSLabelledField<FieldContent: View>: View {
    let label: String
    @ViewBuilder let field: () -> FieldContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(label)
            field()
        }
    }
}

/// The brand field (chapter 07): a visible label above it in small muted
/// text, then the field with `dsFieldChrome`. An error turns the border red
/// and says what to do underneath. What the empty field shows is an example of
/// what to type (`dsFieldExample`), never the label.
struct DSTextField: View {
    /// Drawn above the field; nil only for a field made with `init(unlabelled:…)`.
    let label: String?
    /// What VoiceOver calls the field: its label, or the name its caller gave when it has none.
    let voiceOverName: String
    let example: String?
    @Binding var text: String
    var errorMessage: String? = nil
    var isProminent: Bool = false
    var onSubmit: () -> Void = {}

    /// A field with its label above it; the label is also its name for VoiceOver.
    init(
        label: String,
        example: String?,
        text: Binding<String>,
        errorMessage: String? = nil,
        isProminent: Bool = false,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.label = label
        self.voiceOverName = label
        self.example = example
        self._text = text
        self.errorMessage = errorMessage
        self.isProminent = isProminent
        self.onSubmit = onSubmit
    }

    /// A field whose row or sentence already names it, so no label is drawn:
    /// its name for VoiceOver is required, so a field no one can name cannot be written.
    init(
        unlabelled voiceOverName: String,
        example: String?,
        text: Binding<String>,
        errorMessage: String? = nil,
        isProminent: Bool = false,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.label = nil
        self.voiceOverName = voiceOverName
        self.example = example
        self._text = text
        self.errorMessage = errorMessage
        self.isProminent = isProminent
        self.onSubmit = onSubmit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label {
                DSFieldLabel(label)
            }
            TextField(voiceOverName, text: $text, prompt: DS.noFieldPrompt)
                .dsFieldExample(example, isShown: text.isEmpty)
                .onSubmit(onSubmit)
                .dsFieldChrome(isProminent: isProminent, hasError: errorMessage != nil)
            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Status badge

/// The states a piece of work can be in, each with one tone everywhere
/// (brand chapter 07). The word is always shown beside the color.
enum DSStatusTone: Equatable {
    case neutral
    case info
    case success
    case warning
    case danger
    case violet

    var textColor: Color {
        switch self {
        case .neutral: return DS.Colors.textSecondary
        case .info: return DS.Colors.accentSubtleText
        case .success: return DS.Colors.success
        case .warning: return DS.Colors.warning
        case .danger: return DS.Colors.destructiveText
        case .violet: return DS.Colors.violet
        }
    }

    var backgroundColor: Color {
        switch self {
        case .neutral: return DS.Colors.surface2
        case .info: return DS.Colors.accentSubtle
        case .success: return DS.Colors.successSoft
        case .warning: return DS.Colors.warningSoft
        case .danger: return DS.Colors.destructiveSoft
        case .violet: return DS.Colors.violetSoft
        }
    }

    /// A 1 pt edge around the badge, only where its fill would otherwise
    /// vanish: the neutral tone's fill is the quiet panel's own, so on a row
    /// of that panel it needs an edge to read as a pill.
    var edgeColor: Color? {
        switch self {
        case .neutral: return DS.Colors.borderSubtle
        case .info, .success, .warning, .danger, .violet: return nil
        }
    }
}

/// A short status or category word in a fully rounded pill: a 6 pt dot in
/// the tone's colour, the word at 13 pt medium, on the tone's soft fill (and
/// the neutral tone's 1 pt edge, `DSStatusTone.edgeColor`).
struct DSStatusBadge: View {
    let text: String
    let tone: DSStatusTone

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(tone.textColor)
                .frame(width: 6, height: 6)
            Text(text)
                .font(DS.Typography.smallMedium)
                .foregroundColor(tone.textColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        // Circular ends: a capsule's default (continuous) corners overshoot a
        // pill's height, which shows as ticks at its ends once it is outlined.
        .background(Capsule(style: .circular).fill(tone.backgroundColor))
        .overlay {
            if let edgeColor = tone.edgeColor {
                Capsule(style: .circular).strokeBorder(edgeColor, lineWidth: 1)
            }
        }
    }
}

// MARK: - Keycap

/// A key as it is written in the interface: JetBrains Mono 11 medium, 6 pt
/// corners, on a quiet fill with a hairline outline — or, on night, white
/// text on a soft white fill. The text is drawn exactly as given: a caller
/// who writes "Esc" gets "Esc", never "ESC".
struct DSKeycap: View {
    let keyName: String
    let isOnNight: Bool

    init(_ keyName: String, isOnNight: Bool = false) {
        self.keyName = keyName
        self.isOnNight = isOnNight
    }

    var body: some View {
        Text(keyName)
            .font(DS.Typography.mono(size: 11, weight: .medium))
            .textCase(nil)
            .foregroundColor(isOnNight ? DS.Colors.textOnNight : DS.Colors.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(isOnNight ? DS.Colors.keycapFillOnNight : DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .strokeBorder(DS.Colors.borderStrong, lineWidth: isOnNight ? 0 : 1)
            )
            .fixedSize()
    }
}

// MARK: - Fact list

/// Short facts, one to a row, each led by a check mark: 14 pt medium, 6 pt
/// between rows. For what a step does or what stays private.
struct DSFactList: View {
    let facts: [String]
    let textColor: Color

    init(facts: [String], textColor: Color = DS.Colors.textPrimary) {
        self.facts = facts
        self.textColor = textColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // By position, so two facts that read the same stay two rows.
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Decoration: VoiceOver reads the fact alone, never
                    // "Selected" or "checkmark" before it.
                    Image(systemName: "checkmark")
                        .font(DS.Typography.interface(size: 11, weight: .semibold))
                        .foregroundColor(textColor)
                        .accessibilityHidden(true)
                    Text(fact)
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(textColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Pointer Cursor (AppKit Bridge)

/// Uses AppKit's cursor rect system to reliably show a pointing hand cursor.
/// More reliable than NSCursor.push()/pop() inside SwiftUI's .onHover because
/// cursor rects are managed at the window level and don't conflict with
/// SwiftUI's internal cursor handling.
private class PointerCursorNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}

private struct PointerCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        return PointerCursorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Invalidate cursor rects when the view updates (e.g., resizes)
        // so AppKit recalculates the cursor area.
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

// MARK: - I-Beam Cursor (AppKit Bridge)

/// Uses AppKit's cursor rect system to reliably show an I-beam (text selection) cursor.
/// Same approach as PointerCursorView — cursor rects are managed at the window level
/// and don't conflict with SwiftUI's internal cursor handling.
/// Unlike NSCursor.push()/pop() in .onHover, this avoids cursor stack imbalance
/// when the mouse moves quickly between views.
private class IBeamCursorNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }

    /// Pass through all mouse events so the TextField underneath still receives
    /// focus, clicks, and text selection. Cursor rects are registered with the
    /// window (via resetCursorRects) and work independently of hit testing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}

struct IBeamCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        return IBeamCursorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Invalidate cursor rects when the view updates (e.g., resizes)
        // so AppKit recalculates the cursor area.
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

// MARK: - Native Tooltip

extension View {
}

// MARK: - Color Utilities

extension NSColor {
    /// An sRGB color from a hex string like "#0D66DA" or "0D66DA".
    convenience init(brandHex: String) {
        let hexSanitized = brandHex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")

        var rgbValue: UInt64 = 0
        Scanner(string: hexSanitized).scanHexInt64(&rgbValue)

        let red = CGFloat((rgbValue & 0xFF0000) >> 16) / 255.0
        let green = CGFloat((rgbValue & 0x00FF00) >> 8) / 255.0
        let blue = CGFloat(rgbValue & 0x0000FF) / 255.0

        self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// A color with one value for light appearance and one for dark,
    /// resolved by AppKit (and SwiftUI) against the appearance it's drawn in.
    static func brandDynamic(lightHex: String, darkHex: String) -> NSColor {
        let lightColor = NSColor(brandHex: lightHex)
        let darkColor = NSColor(brandHex: darkHex)
        return NSColor(name: nil) { appearance in
            let isDarkAppearance = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDarkAppearance ? darkColor : lightColor
        }
    }
}

extension Color {
    /// Create a Color from a hex string like "#FF5733" or "FF5733".
    init(hex: String) {
        self.init(nsColor: NSColor(brandHex: hex))
    }

    /// A brand color with a light and a dark value that follows the
    /// appearance of the view it's drawn in.
    init(lightHex: String, darkHex: String) {
        self.init(nsColor: NSColor.brandDynamic(lightHex: lightHex, darkHex: darkHex))
    }
}
