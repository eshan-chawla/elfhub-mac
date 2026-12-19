//
//  ElfImporter.swift
//  elfhub
//
//  Importing a .elf: `preview` reads and checks the whole file (see
//  ElfImportValidator) and describes what would be added — writing
//  nothing. `install` unpacks it into Application Support/elfhub/Imports/
//  <uuid>/, checking every path again, then moves it into Elfs/ as a new
//  elf: a name of its own if it clashes ("Juniper 2"), its web and folder
//  switches back to the defaults (an import can't grant itself more), no
//  folder grants, the model it was made with when this Mac has it (else the
//  main elf's), and its chats under new ids, as its one ongoing chat.
//

import Foundation

struct ElfImportPreview {
    let elfName: String
    let emoji: String
    let description: String
    /// Files in its folder (soul, skills, notes, files).
    let fileCount: Int
    let includesProfile: Bool
    let chats: [ChatConversation]
    var chatCount: Int { chats.count }
    /// This Mac's model matching the one it was made with, if any.
    let matchingConfigurationIdentifier: UUID?
    /// Said when it was made with a model this Mac doesn't have.
    let modelHint: String?
    let configuration: ElfConfiguration
    /// Its folder's files, as paths inside the folder ("files/trip.md").
    let elfFiles: [(path: String, data: Data)]
}

enum ElfImporter {
    /// A .elf larger than this isn't even read.
    static let maximumPackageBytes = 110 * 1024 * 1024
    static let maximumToneCharacters = 200
    static let maximumLanguageCharacters = 80
    static let maximumDescriptionCharacters = 300

    /// What an imported Elf may reach on arrival: nothing beyond its own folder
    /// (no web, no folders, no Calendar, Reminders, Contacts, Messages, connectors or commands) until the user switches it on.
    static let capabilitiesForImportedElf = ElfConfiguration.Capabilities(
        webEnabled: false,
        allowsWebAndUserFoldersTogether: false,
        calendarEnabled: false,
        remindersEnabled: false,
        contactsEnabled: false,
        messagesEnabled: false,
        connectorsEnabled: false,
        commandsEnabled: false
    )

    static func preview(packageURL: URL, elfManager: ElfManager, configurations: [ProviderConfiguration]) throws -> ElfImportPreview {
        try preview(validatedPackage: try readAndValidate(packageURL: packageURL), elfManager: elfManager, configurations: configurations)
    }

    /// Reads (at most 110 MB, following links to the real file) and checks
    /// a .elf. Pure work on the file — run it off the main thread.
    nonisolated static func readAndValidate(packageURL: URL) throws -> ElfValidatedPackage {
        let resolvedPackageURL = packageURL.resolvingSymlinksInPath()
        guard let packageSize = (try? resolvedPackageURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])).flatMap({ resourceValues in
            resourceValues.isRegularFile == true ? resourceValues.fileSize : nil
        }) else { throw ElfImportRejection.notAnElfFile }
        guard packageSize <= maximumPackageBytes else { throw ElfImportRejection.tooLarge }
        guard let packageData = try? Data(contentsOf: resolvedPackageURL), packageData.count <= maximumPackageBytes else {
            throw ElfImportRejection.notAnElfFile
        }
        return try ElfImportValidator.validate(packageData: packageData)
    }

    static func preview(validatedPackage: ElfValidatedPackage, elfManager: ElfManager, configurations: [ProviderConfiguration]) throws -> ElfImportPreview {
        let elfFiles: [(path: String, data: Data)] = validatedPackage.files.compactMap { packagedFile in
            guard packagedFile.path.hasPrefix("elf/") else { return nil }
            return (String(packagedFile.path.dropFirst("elf/".count)), packagedFile.data)
        }
        var configuration = elfFiles.first { $0.path == "elf.json" }
            .flatMap { try? JSONDecoder().decode(ElfConfiguration.self, from: $0.data) } ?? ElfConfiguration()
        if configuration.identity.name.trimmingCharacters(in: .whitespaces).isEmpty {
            configuration.identity.name = validatedPackage.manifest.elf.name
        }
        // Within the editor's limits: a file can't hand an elf settings
        // the app itself would never save.
        configuration.behaviour.tone = String(configuration.behaviour.tone.prefix(maximumToneCharacters))
        configuration.behaviour.language = String(configuration.behaviour.language.prefix(maximumLanguageCharacters))
        configuration.identity.description = String(configuration.identity.description.prefix(maximumDescriptionCharacters))
        let chatDecoder = ChatConversationStore.makeJSONDecoder()
        let chats = validatedPackage.files
            .filter { $0.path.hasPrefix("chats/") }
            .compactMap { try? chatDecoder.decode(ChatConversation.self, from: $0.data) }

        let preferredModels = configuration.preferredModels
        let matchingConfiguration = configurations.first { configuration in
            guard let preferredModelName = preferredModels?.languageModelName, !preferredModelName.isEmpty else { return false }
            return configuration.model == preferredModelName
                && (preferredModels?.languageModelPreset == nil || configuration.presetIdentifier == preferredModels?.languageModelPreset)
        }
        var modelHint: String?
        if matchingConfiguration == nil, let preferredModelName = preferredModels?.languageModelName, !preferredModelName.isEmpty {
            modelHint = String(
                localized: "It was made with \(preferredModelName), which isn't set up here, so it will use your main Elf's model until you pick one on its page.",
                comment: "Elf import preview: the imported Elf's model isn't set up here; the model's name."
            )
        }

        return ElfImportPreview(
            elfName: uniqueName(startingFrom: configuration.identity.name, elfManager: elfManager),
            emoji: ElfNameRules.normalizedEmoji(configuration.identity.emoji),
            description: configuration.identity.description,
            fileCount: elfFiles.filter { $0.path != "elf.json" }.count,
            includesProfile: validatedPackage.manifest.includesProfile,
            chats: chats,
            matchingConfigurationIdentifier: matchingConfiguration?.id,
            modelHint: modelHint,
            configuration: configuration,
            elfFiles: elfFiles
        )
    }

    /// The name, or "Name 2", "Name 3"… — whatever the name rules accept
    /// next to the elfs already here ("Imported elf" when the name itself
    /// can't be used).
    static func uniqueName(startingFrom proposedName: String, elfManager: ElfManager) -> String {
        let otherElfNames = ElfNameRules.namesInUse(byElfs: elfManager.elfs, excludingElfWithIdentifier: nil)
        func isUsable(_ candidateName: String) -> Bool {
            ElfNameRules.problems(forName: candidateName, otherElfNames: otherElfNames).allSatisfy(\.isWarning)
        }
        let trimmedName = String(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ElfNameRules.nameCharacterLimit - 3))
        let baseName = ElfNameRules.problems(forName: trimmedName, otherElfNames: []).allSatisfy(\.isWarning) ? trimmedName : "Imported Elf"
        if isUsable(baseName) { return baseName }
        for suffixNumber in 2...99 where isUsable("\(baseName) \(suffixNumber)") {
            return "\(baseName) \(suffixNumber)"
        }
        return "Imported Elf \(Int.random(in: 100...999))"
    }

    nonisolated static var defaultImportsDirectory: URL {
        ElfHome.defaultElfhubDataDirectory.appendingPathComponent("Imports", isDirectory: true)
    }

    /// Staging folders left behind by an import that never finished (elfhub
    /// quit or crashed mid-way). Nothing in them is used again, so they go.
    nonisolated static func removeLeftoverStagingFolders(importsDirectory: URL = defaultImportsDirectory) {
        let leftoverFolderNames = (try? FileManager.default.contentsOfDirectory(atPath: importsDirectory.path)) ?? []
        for leftoverFolderName in leftoverFolderNames where UUID(uuidString: leftoverFolderName) != nil {
            try? FileManager.default.removeItem(at: importsDirectory.appendingPathComponent(leftoverFolderName, isDirectory: true))
        }
    }

    /// Unpacks and adds the elf; chats are handed to `onImportedChat`.
    @discardableResult
    static func install(
        _ importPreview: ElfImportPreview,
        elfManager: ElfManager,
        importsDirectory: URL = ElfImporter.defaultImportsDirectory,
        onImportedChat: (ChatConversation) -> Void
    ) throws -> Elf {
        let fileManager = FileManager.default
        let stagingDirectory = importsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        var hasMovedIntoElfs = false
        defer { if !hasMovedIntoElfs { try? fileManager.removeItem(at: stagingDirectory) } }

        let stagingHome = ElfHome(directory: stagingDirectory)
        for elfFile in importPreview.elfFiles where elfFile.path != "elf.json" {
            // Only the elf's own parts, judged by where the path really lands
            // (as elf tools' paths are), never the app's own files.
            let firstPathComponent = String(elfFile.path.split(separator: "/").first ?? "")
            // A file from 0.0.1 carries the user notes as profile.md.
            let installedPath = elfFile.path == ElfHome.legacyUserNotesFileName ? ElfHome.userNotesFileName : elfFile.path
            // An imported Elf is a side Elf: it shares the main Elf's notes
            // about the user, so notes about whoever made the file stay out.
            if firstPathComponent == ElfHome.userNotesFileName || firstPathComponent == ElfHome.legacyUserNotesFileName { continue }
            guard ElfImportValidator.elfFolderTopLevelNames.contains(firstPathComponent),
                  let destinationURL = try? stagingHome.resolvedURLForElfTool(installedPath, access: .read) else { continue }
            var fileData = elfFile.data
            // The soul within the editor's limit.
            if firstPathComponent == "soul.md" {
                fileData = Data(String(String(decoding: fileData, as: UTF8.self).prefix(ElfHome.soulCharacterLimit)).utf8)
            }
            try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Written fresh: plain files, never executable.
            try fileData.write(to: destinationURL, options: .atomic)
        }
        // Belt and braces: whatever happened, no grants and no app data come
        // from the file.
        try? fileManager.removeItem(at: stagingHome.accessURL)
        try? fileManager.removeItem(at: stagingHome.appDataDirectory)

        var importedConfiguration = importPreview.configuration
        importedConfiguration.identity.name = importPreview.elfName
        importedConfiguration.identity.emoji = importPreview.emoji
        importedConfiguration.identity.avatarColorIndex = importedConfiguration.identity.avatarColorIndex
            .map(ElfAvatarAppearance.normalizedFillIndex)
        // At most five other names, none clashing with the elfs here.
        let namesHere = ElfNameRules.namesInUse(byElfs: elfManager.elfs, excludingElfWithIdentifier: nil)
        importedConfiguration.identity.aliases = Array(
            ElfNameRules.cleanedAliases(importedConfiguration.identity.aliases, elfName: importPreview.elfName)
                .filter { alias in ElfNameRules.problems(forName: alias, otherElfNames: namesHere).allSatisfy(\.isWarning) }
                .prefix(ElfNameRules.maximumAliasCount)
        )
        // Whoever made the file decides nothing about this Mac: the web, folders,
        // Calendar, Reminders, Contacts and Messages start off, until the user switches them on.
        importedConfiguration.capabilities = Self.capabilitiesForImportedElf
        try stagingHome.writeConfiguration(importedConfiguration)
        try stagingHome.createIfNeeded(configuration: importedConfiguration, createsUserNotes: false)
        try stagingHome.writeLocalSettings(ElfLocalSettings(languageModelConfigurationIdentifier: importPreview.matchingConfigurationIdentifier))

        let elfsDirectory = elfManager.mainElf.home.directory.deletingLastPathComponent()
        let elfsFolderItemNames = (try? fileManager.contentsOfDirectory(atPath: elfsDirectory.path)) ?? []
        let elfIdentifier = ElfNameRules.uniqueIdentifier(
            forName: importPreview.elfName,
            existingIdentifiers: Set(elfManager.elfs.map(\.id)).union(elfsFolderItemNames)
        )
        let elfDirectory = elfsDirectory.appendingPathComponent(elfIdentifier, isDirectory: true)
        try fileManager.moveItem(at: stagingDirectory, to: elfDirectory)
        hasMovedIntoElfs = true
        elfManager.reloadRoster()
        guard let importedElf = elfManager.elf(withIdentifier: elfIdentifier) else { throw ElfManagerError.unknownElf(elfIdentifier) }

        var importedChats: [ChatConversation] = []
        for exportedChat in importPreview.chats {
            var importedChat = ChatConversation(id: UUID(), title: exportedChat.title, createdAt: exportedChat.createdAt, messages: [])
            // Ordinary exchanges with new ids: nothing from the file can pose
            // as a task report or point at screenshots or changes here.
            importedChat.messages = exportedChat.messages.filter { $0.kind == .exchange }.map { exportedMessage in
                StoredChatMessage(
                    role: exportedMessage.role,
                    text: exportedMessage.text,
                    createdAt: exportedMessage.createdAt,
                    isError: exportedMessage.isError,
                    inputSource: exportedMessage.inputSource,
                    notepad: exportedMessage.notepad,
                    speakingElfIdentifier: exportedMessage.role == .assistant ? importedElf.id : nil
                )
            }
            importedChat.updatedAt = exportedChat.updatedAt
            importedChats.append(importedChat)
        }
        // A side elf has one ongoing chat: what came with it becomes that chat.
        if var importedThread = ChatConversation.mergedElfThread(
            from: importedChats,
            elfIdentifier: importedElf.id,
            title: importedElf.configuration.identity.name
        ) {
            // Its user lines were written by the file's author: memory must never fold them, even once this Elf is deleted.
            importedThread.wasImportedWithAnElf = true
            onImportedChat(importedThread)
        }
        return importedElf
    }
}
