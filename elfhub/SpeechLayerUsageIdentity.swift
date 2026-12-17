import Foundation

// The provider a speech-to-text take or a spoken reply is billed under, as the spend-limit checks see it. There is exactly
// one function for speech-to-text and one for voice, and each answers with the identity the senders record their usage
// under (`SpeechServiceUsageTarget.providerIdentity`), so a limit is checked against the very spend it counts.

enum SpeechLayerUsageIdentity {
    /// Who a take with this speech-to-text choice is sent to. Nil when the Whisper address isn't an address: nothing would
    /// be sent, so there is nothing to limit.
    static func speechToText(_ choice: TranscriptionProviderChoice, whisperBaseURL: String) -> UsageProviderIdentity? {
        switch choice {
        case .appleOnDevice, .onDeviceModel:
            return .onThisMac
        case .assemblyAI:
            return SpeechServiceUsageTarget.assemblyAIStream.providerIdentity
        case .elevenLabsScribe:
            return SpeechServiceUsageTarget.elevenLabsScribeBatch.providerIdentity
        case .openAILive:
            return SpeechServiceUsageTarget.openAILiveStream.providerIdentity
        case .openAICompatibleWhisper:
            return UsageProviderIdentity.forSpeechEndpoint(baseURL: whisperBaseURL)
        }
    }

    /// Who the main voice's characters are sent to. Nil when the voice is off (nothing is spoken, nothing is sent).
    static func voice(_ mode: SpeechOutputMode, openAICompatibleSpeechBaseURL: String) -> UsageProviderIdentity? {
        switch mode {
        case .off:
            return nil
        case .system, .onDeviceModel:
            return .onThisMac
        case .elevenLabs:
            return SpeechServiceUsageTarget.elevenLabsVoice.providerIdentity
        case .openAICompatibleSpeech:
            return UsageProviderIdentity.forSpeechEndpoint(baseURL: openAICompatibleSpeechBaseURL)
        }
    }

    /// Who an Elf's voice is sent to: its own choice, or the main voice for "same as main".
    static func voice(
        _ elfSpeechChoice: ElfSpeechChoice,
        mainMode: SpeechOutputMode,
        openAICompatibleSpeechBaseURL: String
    ) -> UsageProviderIdentity? {
        switch elfSpeechChoice {
        case .sameAsMain:
            return voice(mainMode, openAICompatibleSpeechBaseURL: openAICompatibleSpeechBaseURL)
        case .off:
            return nil
        case .system, .onDeviceModel:
            return .onThisMac
        case .elevenLabs:
            return voice(.elevenLabs, openAICompatibleSpeechBaseURL: openAICompatibleSpeechBaseURL)
        case .openAICompatible:
            return voice(.openAICompatibleSpeech, openAICompatibleSpeechBaseURL: openAICompatibleSpeechBaseURL)
        }
    }
}

extension SpendLimitGate {
    /// Asked at key-down, before anything is recorded or opened. A take already under way is never asked again.
    func checkSpeechToText(_ choice: TranscriptionProviderChoice, whisperBaseURL: String) -> SpendLimitCheck {
        guard let providerIdentity = SpeechLayerUsageIdentity.speechToText(choice, whisperBaseURL: whisperBaseURL) else {
            return .allowed
        }
        return check(providerIdentity)
    }

    /// Asked when a reply's voice is chosen. Nil (voice off) has nothing to limit.
    func checkVoice(_ providerIdentity: UsageProviderIdentity?) -> SpendLimitCheck {
        guard let providerIdentity else { return .allowed }
        return check(providerIdentity)
    }
}

extension SpendLimitCheck {
    /// The pill line for a speech-to-text key-down this check refused; nil when it was allowed.
    var speechToTextRefusalPillText: String? {
        guard case .stopped(let spendLimitReachedError) = self else { return nil }
        return spendLimitReachedError.speechToTextRefusal
    }

    /// The pill line for a reply shown but not spoken because of this check; nil when it was allowed.
    var voiceSkippedPillText: String? {
        guard case .stopped(let spendLimitReachedError) = self else { return nil }
        return spendLimitReachedError.voiceSkippedPillText
    }
}
