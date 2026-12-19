//
//  PrivateWebsiteList.swift
//  elfhub
//
//  Websites elfhub never looks at or acts on: banks and payment sites,
//  patient portals, password vaults. Screenshots and Accessibility outlines
//  omit a browser that shows one or whose pages couldn't be checked.
//  Acting on a private website is the user's own step. A site
//  matches with all its subdomains; patient portals that live on their
//  hospital's domain (mychart.<hospital>.org) match by name. Editable in
//  Settings › Privacy and permissions; kept in UserDefaults.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class PrivateWebsiteList: ObservableObject {
    static let shared = PrivateWebsiteList()

    nonisolated static let defaultPrivateWebsiteDomains: [String] = [
        // Banks and payments.
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "capitalone.com", "usbank.com",
        "pnc.com", "schwab.com", "fidelity.com", "vanguard.com", "americanexpress.com", "discover.com",
        "paypal.com", "venmo.com", "wise.com", "revolut.com", "coinbase.com", "robinhood.com",
        "rbcroyalbank.com", "td.com", "tdbank.com", "scotiabank.com", "bmo.com", "cibc.com", "tangerine.ca",
        "simplii.com", "desjardins.com", "hsbc.com", "barclays.co.uk", "monzo.com", "starlingbank.com",
        // Health.
        "mychart.com", "followmyhealth.com", "kp.org", "myhealth.va.gov", "patient.athenahealth.com",
        // Password vaults.
        "vault.bitwarden.com", "my.1password.com", "1password.com", "lastpass.com", "app.dashlane.com",
        "keepersecurity.com", "pass.proton.me",
    ]

    /// Host names (the first part) that mean a patient portal or online
    /// banking on an organization's own domain.
    nonisolated static let privateHostFirstLabels: Set<String> = ["mychart", "patientportal", "onlinebanking"]

    private static let privateWebsiteDomainsKey = "privateWebsiteDomains"
    private static let isGuardEnabledKey = "isPrivateWebsiteGuardEnabled"

    @Published private(set) var privateWebsiteDomains: [String]
    /// The whole guard, on by default (Settings › Privacy and permissions). Off: browsers
    /// aren't left out of screenshots, pages are read, and acting on these
    /// sites isn't the user's step any more.
    @Published private(set) var isGuardEnabled: Bool
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        privateWebsiteDomains = userDefaults.stringArray(forKey: Self.privateWebsiteDomainsKey)
            ?? Self.defaultPrivateWebsiteDomains
        isGuardEnabled = userDefaults.object(forKey: Self.isGuardEnabledKey) as? Bool ?? true
    }

    func setGuardEnabled(_ isEnabled: Bool) {
        isGuardEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: Self.isGuardEnabledKey)
    }

    func isPrivate(host: String?) -> Bool {
        guard isGuardEnabled else { return false }
        return Self.isPrivate(host: host, domains: privateWebsiteDomains)
    }

    nonisolated static func isPrivate(host: String?, domains: [String]) -> Bool {
        guard let loweredHost = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !loweredHost.isEmpty else {
            return false
        }
        if let firstLabel = loweredHost.split(separator: ".").first, privateHostFirstLabels.contains(String(firstLabel)) {
            return true
        }
        return domains.contains { privateDomain in
            let loweredDomain = privateDomain.lowercased()
            return loweredHost == loweredDomain || loweredHost.hasSuffix("." + loweredDomain)
        }
    }

    /// Turns what the user typed ("https://www.mybank.com/login") into a
    /// domain ("mybank.com"), or nil when it isn't one.
    nonisolated static func domain(fromUserEntry userEntry: String) -> String? {
        var trimmedEntry = userEntry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmedEntry.contains("://") {
            trimmedEntry = "https://" + trimmedEntry
        }
        guard var host = URL(string: trimmedEntry)?.host, host.contains("."), !host.contains(" ") else { return nil }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host
    }

    func addPrivateWebsite(_ userEntry: String) {
        guard let domain = Self.domain(fromUserEntry: userEntry), !privateWebsiteDomains.contains(domain) else { return }
        privateWebsiteDomains.append(domain)
        persist()
    }

    func removePrivateWebsite(_ domain: String) {
        privateWebsiteDomains.removeAll { $0 == domain }
        persist()
    }

    func resetToDefaults() {
        privateWebsiteDomains = Self.defaultPrivateWebsiteDomains
        persist()
    }

    private func persist() {
        userDefaults.set(privateWebsiteDomains, forKey: Self.privateWebsiteDomainsKey)
    }

    struct BrowserScreenshotExclusions {
        var excludedProcessIdentifiers: Set<pid_t> = []
        var uncheckedProcessIdentifiers: Set<pid_t> = []
    }

    nonisolated static let browsersLeftOutUncheckedLabelNote =
        " (browser windows are left out: elfhub couldn't check them for private websites)"

    nonisolated static func browserProcessesToLeaveOut(
        scansByProcessIdentifier: [pid_t: BrowserPageHostsScan],
        isPrivateHost: (String) -> Bool
    ) -> Set<pid_t> {
        Set(scansByProcessIdentifier.compactMap { processIdentifier, scan in
            switch scan {
            case .couldNotTell: return processIdentifier
            case let .hosts(hosts): return hosts.contains(where: isPrivateHost) ? processIdentifier : nil
            }
        })
    }

    static func browserScreenshotExclusions(_ browserProcessIdentifiers: Set<pid_t>) async -> BrowserScreenshotExclusions {
        guard shared.isGuardEnabled else { return BrowserScreenshotExclusions() }
        var scansByProcessIdentifier: [pid_t: BrowserPageHostsScan] = [:]
        for browserProcessIdentifier in browserProcessIdentifiers {
            scansByProcessIdentifier[browserProcessIdentifier] = await AccessibilityElementLocator.pageHostsScanInWindows(
                processIdentifier: browserProcessIdentifier, hasOnScreenWindow: true
            )
        }
        return BrowserScreenshotExclusions(
            excludedProcessIdentifiers: browserProcessesToLeaveOut(
                scansByProcessIdentifier: scansByProcessIdentifier, isPrivateHost: { shared.isPrivate(host: $0) }
            ),
            uncheckedProcessIdentifiers: Set(scansByProcessIdentifier.compactMap { processIdentifier, scan in
                scan == .couldNotTell ? processIdentifier : nil
            })
        )
    }

    static func browserProcessesToLeaveOutOfScreenshots(_ browserProcessIdentifiers: Set<pid_t>) async -> Set<pid_t> {
        await browserScreenshotExclusions(browserProcessIdentifiers).excludedProcessIdentifiers
    }

    /// Existing page readers can verify their target from browser metadata
    /// even when Accessibility could only read some or none of the windows.
    static func isFrontmostBrowserShowingPrivateWebsite() async -> Bool {
        guard shared.isGuardEnabled,
              let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              AccessibilityElementLocator.isBrowser(bundleIdentifier: frontmostApplication.bundleIdentifier) else { return false }
        let knownHosts = await AccessibilityElementLocator.knownPageHostsInWindows(
            processIdentifier: frontmostApplication.processIdentifier
        )
        return knownHosts.contains(where: { shared.isPrivate(host: $0) })
    }
}

// MARK: - Settings UI

/// Settings › Privacy and permissions editor for private websites.
struct PrivateWebsiteListEditor: View {
    @ObservedObject var privateWebsiteList: PrivateWebsiteList
    let hasAccessibilityPermission: Bool
    @State private var newWebsiteEntry = ""
    @State private var isShowingAllWebsites = false

    private var websitesToShow: [String] {
        let userAddedWebsites = privateWebsiteList.privateWebsiteDomains.filter { !PrivateWebsiteList.defaultPrivateWebsiteDomains.contains($0) }
        guard !isShowingAllWebsites else { return privateWebsiteList.privateWebsiteDomains }
        return userAddedWebsites
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsToggleRow(
                iconName: "lock.shield",
                title: String(
                    localized: "Keep private websites private",
                    comment: "Settings › Privacy: title of the private websites toggle."
                ),
                detail: String(
                    localized: "Out of screenshots; elfhub never reads them, and Elfs never click or type there.",
                    comment: "Settings › Privacy: detail of the private websites toggle."
                ),
                info: String(
                    localized: "While a browser has one of these open (banks, patient portals, password vaults — and any site you add), its windows are left out of screenshots, elfhub doesn't read the page, and it won't click or type there. On by default. Dictate still types your own words there, but reads nothing from the page.",
                    comment: "Settings › Privacy: info of the private websites toggle."
                ),
                isOn: Binding(
                    get: { privateWebsiteList.isGuardEnabled },
                    set: { privateWebsiteList.setGuardEnabled($0) }
                )
            )

            if privateWebsiteList.isGuardEnabled && !hasAccessibilityPermission {
                Text("Without Accessibility, we can't tell which site a browser shows, so browser windows are left out of what Elfs see. Turn on Accessibility in System Settings to include them.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                Button(action: WindowPositionManager.openAccessibilitySettings) {
                    PermissionPillLabel(title: String(
                        localized: "Open System Settings",
                        comment: "Settings › Privacy: button that opens Accessibility settings."
                    ))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }

            VStack(alignment: .leading, spacing: 8) {

            ForEach(websitesToShow, id: \.self) { privateDomain in
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                        .frame(width: 16)
                    Text(privateDomain)
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Spacer()
                    Button(action: { privateWebsiteList.removePrivateWebsite(privateDomain) }) {
                        Image(systemName: "minus.circle")
                            .font(DS.Typography.interface(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Let elfhub see this website")
                    .accessibilityLabel("Let elfhub see this website")
                }
                .padding(.vertical, 2)
            }

            DSLabelledField(label: String(
                localized: "Add a website",
                comment: "Settings › Privacy: label of the field for adding a private website."
            )) {
                HStack(spacing: 8) {
                    TextField("Add a website", text: $newWebsiteEntry, prompt: DS.noFieldPrompt)
                        .dsFieldExample("mybank.com", isShown: newWebsiteEntry.isEmpty)
                        .dsFieldChrome()
                        .onSubmit(addEnteredWebsite)
                    Button("Add", action: addEnteredWebsite)
                        .pointerCursor()
                        .disabled(PrivateWebsiteList.domain(fromUserEntry: newWebsiteEntry) == nil)
                }
            }

            HStack(spacing: 12) {
                Button(action: { isShowingAllWebsites.toggle() }) {
                    Text(isShowingAllWebsites
                         ? String(localized: "Show only the ones I added", comment: "Settings › Privacy: link that hides the built-in private websites.")
                         : String(
                             localized: "Show the built-in list (\(PrivateWebsiteList.defaultPrivateWebsiteDomains.count))",
                             comment: "Settings › Privacy: link that shows the built-in private websites; the value is their count."
                         ))
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.accentText)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                Button(action: { privateWebsiteList.resetToDefaults() }) {
                    Text("Reset to defaults")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            .padding(.top, 4)
            }
            // The list stays editable but reads as inactive while the guard is off.
            .opacity(privateWebsiteList.isGuardEnabled ? 1 : 0.5)
        }
        .padding(.bottom, 10)
    }

    private func addEnteredWebsite() {
        privateWebsiteList.addPrivateWebsite(newWebsiteEntry)
        newWebsiteEntry = ""
    }
}
