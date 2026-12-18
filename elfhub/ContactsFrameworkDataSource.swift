//
//  ContactsFrameworkDataSource.swift
//  elfhub
//
//  The real Contacts behind `ContactsDataSource`, through the Contacts
//  framework. Access is asked for only when the user turns the Contacts
//  switch on (or presses Allow access), with NSContactsUsageDescription.
//  A lookup fetches only the name keys and the keys for the fields asked
//  for, for people whose name matches; there is no listing. The unit-test
//  host never makes one (it uses InMemoryContactsDataSource).
//

import Contacts
import Foundation

@MainActor
final class ContactsFrameworkDataSource: ContactsDataSource {
    /// Made on first use, so nothing touches Contacts until the group is used.
    private lazy var contactStore = CNContactStore()

    var accessStatus: MacDataAccessStatus {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        // Limited access (a chosen few) reads as off: elfhub asks for all or none.
        @unknown default: return .denied
        }
    }

    func requestFullAccess() async -> MacDataAccessStatus {
        _ = try? await contactStore.requestAccess(for: .contacts)
        return accessStatus
    }

    /// Off the main thread: the lookup runs on a background task with a store of its own.
    func contacts(matchingName name: String, fields: Set<MacContactField>, limit: Int) async throws -> MacContactLookupResult {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        return try await Task.detached(priority: .userInitiated) {
            try Self.lookUpContacts(matchingName: name, fields: fields, limit: limit)
        }.value
    }

    nonisolated private static func lookUpContacts(matchingName name: String, fields: Set<MacContactField>, limit: Int) throws -> MacContactLookupResult {
        var keysToFetch: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        if fields.contains(.phone) { keysToFetch.append(CNContactPhoneNumbersKey as CNKeyDescriptor) }
        if fields.contains(.email) { keysToFetch.append(CNContactEmailAddressesKey as CNKeyDescriptor) }
        if fields.contains(.birthday) { keysToFetch.append(CNContactBirthdayKey as CNKeyDescriptor) }
        if fields.contains(.address) { keysToFetch.append(CNContactPostalAddressesKey as CNKeyDescriptor) }
        let matchingContacts: [CNContact]
        do {
            matchingContacts = try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keysToFetch)
        } catch {
            // A read that failed says so (it was never a save).
            throw MacDataSourceError.couldNotRead(error.localizedDescription)
        }
        let maximumValues = ContactsAndMessagesTools.maximumValuesPerField
        let matches = matchingContacts.prefix(limit).map { contact in
            MacContact(
                name: displayName(of: contact),
                phoneNumbers: fields.contains(.phone)
                    ? contact.phoneNumbers.prefix(maximumValues).map { labelled($0.label, $0.value.stringValue) } : [],
                emailAddresses: fields.contains(.email)
                    ? contact.emailAddresses.prefix(maximumValues).map { labelled($0.label, $0.value as String) } : [],
                birthday: fields.contains(.birthday) ? contact.birthday.flatMap(birthdayText) : nil,
                postalAddresses: fields.contains(.address)
                    ? contact.postalAddresses.prefix(maximumValues).map { labelledAddress in
                        let oneLineAddress = CNPostalAddressFormatter.string(from: labelledAddress.value, style: .mailingAddress)
                            .components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: ", ")
                        return labelled(labelledAddress.label, oneLineAddress)
                    } : []
            )
        }
        return MacContactLookupResult(matches: Array(matches), totalMatchCount: matchingContacts.count)
    }

    /// Off the main thread: a store of its own, read on a background task.
    func name(forHandle handle: String) async throws -> String? {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        return try await Task.detached(priority: .userInitiated) {
            let predicate = handle.contains("@")
                ? CNContact.predicateForContacts(matchingEmailAddress: handle)
                : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: handle))
            let keysToFetch: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactOrganizationNameKey as CNKeyDescriptor,
            ]
            do {
                return try CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keysToFetch).first.map(Self.displayName(of:))
            } catch {
                throw MacDataSourceError.couldNotRead(error.localizedDescription)
            }
        }.value
    }

    nonisolated private static func displayName(of contact: CNContact) -> String {
        let fullName = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        return fullName.isEmpty ? contact.organizationName : fullName
    }

    nonisolated private static func labelled(_ label: String?, _ value: String) -> String {
        guard let label, !label.isEmpty else { return value }
        return CNLabeledValue<NSString>.localizedString(forLabel: label) + ": " + value
    }

    nonisolated private static func birthdayText(_ birthday: DateComponents) -> String? {
        guard let month = birthday.month, let day = birthday.day else { return nil }
        let monthAndDay = String(format: "%02d-%02d", month, day)
        guard let year = birthday.year else { return "--" + monthAndDay }
        return String(format: "%04d-", year) + monthAndDay
    }
}
