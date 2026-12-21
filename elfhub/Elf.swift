//
//  Elf.swift
//  elfhub
//
//  The elf is the agent the user talks to. Each elf has a home folder (see
//  ElfHome) holding who it is and what it knows:
//
//    elf.json      its configuration — identity, behaviour, preferred models
//    soul.md       instructions it follows forever (the user writes it; the
//                  elf can only suggest changes)
//    skills/<slug>/SKILL.md  working knowledge, one folder per skill (ElfSkill)
//    user.md       what this Elf knows about the user and a memory of past
//                  chats (every Elf keeps its own)
//    files/        its own working files
//    .elfhub/local-settings.json  which of this Mac's models and voices it
//                  uses (ElfLocalSettings; per Mac, never exported)
//
//  elfhub runs one elf for now; homes are laid out per elf so switching the
//  main elf, and several elfs side by side, can come later.
//

import Foundation

/// An elf and where it lives.
nonisolated struct Elf: Identifiable, Equatable, Sendable {
    /// Also the name of its home folder.
    let id: String
    let home: ElfHome
    var configuration: ElfConfiguration

    var isMainElf: Bool { id == ElfManager.mainElfIdentifier }

    /// An Elf that came from a .elf file (`ElfHome.wasImportedFromElfFile`): the safety rules that hold for someone
    /// else's soul and skills key on this, never on being other than the main Elf.
    var wasImportedFromElfFile: Bool { home.wasImportedFromElfFile }
}

// MARK: - elf.json

/// The elf's configuration, stored as elf.json and carried in exports.
/// Every field decodes with a default, so files from older or newer builds
/// still load.
nonisolated struct ElfConfiguration: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var identity: Identity
    var behaviour: Behaviour
    /// The setup the elf was used with, so an imported elf can suggest it.
    /// Filled in when exporting. Never holds API keys.
    var preferredModels: PreferredModels?
    /// What the elf may reach beyond its own folder.
    var capabilities: Capabilities

    nonisolated struct Capabilities: Codable, Equatable, Sendable {
        /// Web search and opening pages, in background tasks only (a
        /// foreground turn never gets the web). nil: on, for every elf the
        /// user makes, the main one included; a saved false stays off, and
        /// an imported elf arrives with false.
        var webEnabled: Bool?
        /// A task may use both the web and the user's folders. Off by
        /// default, so a page can't steer an elf into the user's files.
        var allowsWebAndUserFoldersTogether: Bool
        /// The Calendar and Reminders tool groups (MacDataTools), each offered
        /// only while the user's Settings switch for it is on too. nil: on, for
        /// every Elf the user makes; an imported Elf arrives with false.
        var calendarEnabled: Bool?
        var remindersEnabled: Bool?
        /// The Contacts and Messages tool groups (ContactsAndMessagesTools), the same way.
        var contactsEnabled: Bool?
        var messagesEnabled: Bool?
        /// The tools of the connector servers the user added (ConnectorTools). nil: on for every
        /// Elf the user made (each call still asks on its card); an imported Elf arrives with false.
        var connectorsEnabled: Bool?
        /// The command tool (`run_command`, A3): runs command lines in the Elf's files folder or a folder the user
        /// granted for changes, each on the approval card unless an allowed pattern covers it. nil: off, for every Elf
        /// (the main one too) until the user switches it on; an imported Elf arrives with false.
        var commandsEnabled: Bool?

        init(
            webEnabled: Bool? = nil,
            allowsWebAndUserFoldersTogether: Bool = false,
            calendarEnabled: Bool? = nil,
            remindersEnabled: Bool? = nil,
            contactsEnabled: Bool? = nil,
            messagesEnabled: Bool? = nil,
            connectorsEnabled: Bool? = nil,
            commandsEnabled: Bool? = nil
        ) {
            self.webEnabled = webEnabled
            self.allowsWebAndUserFoldersTogether = allowsWebAndUserFoldersTogether
            self.calendarEnabled = calendarEnabled
            self.remindersEnabled = remindersEnabled
            self.contactsEnabled = contactsEnabled
            self.messagesEnabled = messagesEnabled
            self.connectorsEnabled = connectorsEnabled
            self.commandsEnabled = commandsEnabled
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            webEnabled = try container.decodeIfPresent(Bool.self, forKey: .webEnabled)
            allowsWebAndUserFoldersTogether = try container.decodeIfPresent(Bool.self, forKey: .allowsWebAndUserFoldersTogether) ?? false
            calendarEnabled = try? container.decodeIfPresent(Bool.self, forKey: .calendarEnabled)
            remindersEnabled = try? container.decodeIfPresent(Bool.self, forKey: .remindersEnabled)
            contactsEnabled = try? container.decodeIfPresent(Bool.self, forKey: .contactsEnabled)
            messagesEnabled = try? container.decodeIfPresent(Bool.self, forKey: .messagesEnabled)
            connectorsEnabled = try? container.decodeIfPresent(Bool.self, forKey: .connectorsEnabled)
            commandsEnabled = try? container.decodeIfPresent(Bool.self, forKey: .commandsEnabled)
        }

        var isWebEnabled: Bool {
            webEnabled ?? true
        }

        var isCalendarEnabled: Bool {
            calendarEnabled ?? true
        }

        var isRemindersEnabled: Bool {
            remindersEnabled ?? true
        }

        var isContactsEnabled: Bool {
            contactsEnabled ?? true
        }

        var isMessagesEnabled: Bool {
            messagesEnabled ?? true
        }

        /// `elfWasImportedFromElfFile`: an imported Elf's switch stays off unless the user turned it on.
        func isConnectorsEnabled(elfWasImportedFromElfFile: Bool) -> Bool {
            connectorsEnabled ?? !elfWasImportedFromElfFile
        }

        var isCommandsEnabled: Bool {
            commandsEnabled ?? false
        }
    }

    nonisolated struct Identity: Codable, Equatable, Sendable {
        var name: String
        /// One emoji the elf goes by in the app; empty for none.
        var emoji: String
        /// A line about what this elf is for.
        var description: String
        /// Other names the elf answers to when the user talks to it ("June"
        /// for Juniper), checked with the same rules as its name.
        var aliases: [String]
        /// Which of the six brand avatar fills (`DS.Colors.elfAvatarFills`)
        /// its avatar uses; nil picks one from the elf's id
        /// (`ElfAvatarAppearance.fillIndex`).
        var avatarColorIndex: Int?

        init(name: String = "elf", emoji: String = "", description: String = "", aliases: [String] = [], avatarColorIndex: Int? = nil) {
            self.name = name
            self.emoji = emoji
            self.description = description
            self.aliases = aliases
            self.avatarColorIndex = avatarColorIndex
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? "elf"
            emoji = try container.decodeIfPresent(String.self, forKey: .emoji) ?? ""
            description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
            aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
            avatarColorIndex = try? container.decodeIfPresent(Int.self, forKey: .avatarColorIndex)
        }
    }

    nonisolated struct Behaviour: Codable, Equatable, Sendable {
        enum ReplyLength: String, Codable, CaseIterable, Sendable {
            /// Whatever soul.md says (by default: one or two sentences,
            /// longer when asked).
            case followSoul
            case short
            case detailed

            var displayName: String {
                switch self {
                case .followSoul: return String(localized: "As \(ElfHome.soulFileName) says",
                    comment: "Elf settings: reply length option that follows soul.md. File names in the arguments (soul.md) are filled in by the app: never translated.")
                case .short: return String(localized: "Always short", comment: "Elf settings: reply length option for short replies.")
                case .detailed: return String(localized: "Detailed", comment: "Elf settings: reply length option for detailed replies.")
                }
            }
        }

        var replyLength: ReplyLength
        /// Free text such as "calm and encouraging"; empty for the soul's tone.
        var tone: String
        /// The language to reply in; empty to answer in the user's language.
        var language: String
        /// Whether the Elf may note personal preferences in user.md.
        var takesNotes: Bool
        /// Whether the elf may save working knowledge as skills.
        var learnsSkills: Bool
        /// Whether the elf may use files outside its home (off by default).
        var fileAccessEnabled: Bool
        /// Whether it may also change those files (off by default).
        var allowsWritingUserFiles: Bool

        init(
            replyLength: ReplyLength = .followSoul,
            tone: String = "",
            language: String = "",
            takesNotes: Bool = true,
            learnsSkills: Bool = true,
            fileAccessEnabled: Bool = false,
            allowsWritingUserFiles: Bool = false
        ) {
            self.replyLength = replyLength
            self.tone = tone
            self.language = language
            self.takesNotes = takesNotes
            self.learnsSkills = learnsSkills
            self.fileAccessEnabled = fileAccessEnabled
            self.allowsWritingUserFiles = allowsWritingUserFiles
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Behaviour()
            replyLength = (try? container.decodeIfPresent(ReplyLength.self, forKey: .replyLength)) ?? defaults.replyLength
            tone = try container.decodeIfPresent(String.self, forKey: .tone) ?? defaults.tone
            language = try container.decodeIfPresent(String.self, forKey: .language) ?? defaults.language
            takesNotes = try container.decodeIfPresent(Bool.self, forKey: .takesNotes) ?? defaults.takesNotes
            learnsSkills = try container.decodeIfPresent(Bool.self, forKey: .learnsSkills) ?? defaults.learnsSkills
            fileAccessEnabled = try container.decodeIfPresent(Bool.self, forKey: .fileAccessEnabled) ?? defaults.fileAccessEnabled
            allowsWritingUserFiles = try container.decodeIfPresent(Bool.self, forKey: .allowsWritingUserFiles) ?? defaults.allowsWritingUserFiles
        }
    }

    nonisolated struct PreferredModels: Codable, Equatable, Sendable {
        /// `TranscriptionProviderChoice` raw value.
        var speechToText: String?
        /// `LanguageModelProviderCatalog` preset id, e.g. "anthropic".
        var languageModelPreset: String?
        var languageModelName: String?
        /// `SpeechOutputMode` raw value.
        var voiceOutput: String?
        /// The voice within that output, e.g. an Apple voice identifier.
        var voiceName: String?
    }

    init(
        identity: Identity = Identity(),
        behaviour: Behaviour = Behaviour(),
        preferredModels: PreferredModels? = nil,
        capabilities: Capabilities = Capabilities()
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.identity = identity
        self.behaviour = behaviour
        self.preferredModels = preferredModels
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        identity = try container.decodeIfPresent(Identity.self, forKey: .identity) ?? Identity()
        behaviour = try container.decodeIfPresent(Behaviour.self, forKey: .behaviour) ?? Behaviour()
        preferredModels = try container.decodeIfPresent(PreferredModels.self, forKey: .preferredModels)
        capabilities = (try? container.decodeIfPresent(Capabilities.self, forKey: .capabilities)) ?? Capabilities()
    }
}

// MARK: - Per-Mac settings

/// A voice from one of the voice services already set up on this Mac.
nonisolated struct ElfVoiceSelection: Codable, Equatable, Sendable {
    /// `SpeechOutputMode` raw value.
    var speechOutputModeRawValue: String
    /// The voice within that service, e.g. an Apple voice identifier; nil
    /// for the service's current voice.
    var voiceIdentifier: String?
}

/// Which of this Mac's language models and voices the elf uses, kept in its
/// home's .elfhub/local-settings.json. These point at things set up on this
/// Mac (a model configuration's id), so they never travel in an export —
/// elf.json's `preferredModels` is the portable suggestion. nil means "same
/// as the main elf".
nonisolated struct ElfLocalSettings: Codable, Equatable, Sendable {
    var languageModelConfigurationIdentifier: UUID?
    var voice: ElfVoiceSelection?
    /// The ElevenLabs voice elfhub gave this side Elf so it doesn't sound
    /// like the others (ElevenLabsVoiceAssignment). Kept once given, so an
    /// Elf keeps its voice; used whenever it speaks with ElevenLabs and the
    /// user hasn't picked one for it.
    var automaticElevenLabsVoiceIdentifier: String?

    init(
        languageModelConfigurationIdentifier: UUID? = nil,
        voice: ElfVoiceSelection? = nil,
        automaticElevenLabsVoiceIdentifier: String? = nil
    ) {
        self.languageModelConfigurationIdentifier = languageModelConfigurationIdentifier
        self.voice = voice
        self.automaticElevenLabsVoiceIdentifier = automaticElevenLabsVoiceIdentifier
    }

    /// A field that can't be read becomes nil instead of failing the file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        languageModelConfigurationIdentifier = try? container.decodeIfPresent(UUID.self, forKey: .languageModelConfigurationIdentifier)
        voice = try? container.decodeIfPresent(ElfVoiceSelection.self, forKey: .voice)
        automaticElevenLabsVoiceIdentifier = try? container.decodeIfPresent(String.self, forKey: .automaticElevenLabsVoiceIdentifier)
    }
}
