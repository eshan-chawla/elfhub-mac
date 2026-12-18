import Foundation
import Testing
@testable import elfhub

/// Collects the reports a speech or voice client sends, so tests never touch the shared ledger.
/// Internal so the speech-to-text and voice client tests reuse it.
final class CapturedSpeechUsageReports: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedReports: [SpeechServiceUsageReport] = []

    var reporter: SpeechServiceUsageReporter {
        { [self] report in
            lock.lock()
            capturedReports.append(report)
            lock.unlock()
        }
    }

    var all: [SpeechServiceUsageReport] {
        lock.lock()
        defer { lock.unlock() }
        return capturedReports
    }
}

/// A speech ledger on a throwaway folder, never the real `speech-usage.json`.
@MainActor
func temporarySpeechLedger(priceList: SpeechServicePriceList = .bundled) -> (SpeechServiceUsageLedger, URL) {
    let storageDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-speech-usage-tests-\(UUID().uuidString)")
    return (SpeechServiceUsageLedger(storageDirectoryURL: storageDirectoryURL, priceList: priceList), storageDirectoryURL)
}

/// Local noon of a day, so a local day string is that day whatever the time zone. Shared by the usage and spend limit tests.
func localNoon(year: Int, month: Int, day: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

@MainActor
struct SpeechServiceUsageTests {

    @Test func theBundledSpeechPricesShipWithADateAndElfhubsServices() {
        let priceList = SpeechServicePriceList.bundled
        #expect(priceList.pricesAsOf == "2026-12-17")
        #expect(priceList.speechToTextEntry(forProvider: "openai", model: "gpt-live-transcribe")?.dollarsPerHour == 1.02)
        #expect(priceList.speechToTextEntry(forProvider: "elevenlabs", model: "scribe_v3_live")?.dollarsPerHour == 0.22)
        #expect(priceList.speechToTextEntry(forProvider: "elevenlabs", model: "scribe_v3")?.dollarsPerHour == 0.2)
        #expect(priceList.speechToTextEntry(forProvider: "assemblyai", model: "u3-rt-pro")?.dollarsPerHour == 0.45)
        #expect(priceList.speechToTextEntry(forProvider: "groq", model: "whisper-large-v3-turbo")?.minimumBilledSecondsPerSend == 10)
        #expect(priceList.voiceEntry(forProvider: "elevenlabs", model: "eleven_flash_v2_5")?.dollarsPerMillionCharacters == 40)
        #expect(priceList.voiceEntry(forProvider: "openai", model: "tts-1-hd")?.dollarsPerMillionCharacters == 30)
        #expect(priceList.voiceEntry(forProvider: "openai", model: "gpt-4o-mini-tts") == nil)
    }

    @Test func everySpeechPriceNamesAServiceElfhubKnows() {
        let priceList = SpeechServicePriceList.bundled
        let knownProviderNames = Set(
            ServiceAccountProvider.allCases.filter { $0 != .customEndpoint }.map(\.priceListName)
        )
        let pricedProviderNames = Set(priceList.speechToText.map(\.provider)).union(priceList.voice.map(\.provider))
        #expect(!pricedProviderNames.isEmpty)
        #expect(pricedProviderNames.isSubset(of: knownProviderNames))
    }

    @Test func groqBillsAtLeastTenSecondsASend() throws {
        let groqTurbo = try #require(SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "https://api.groq.com/openai/v1", modelName: "whisper-large-v3-turbo"))
        let shortSend = SpeechServicePricing.price(groqTurbo.report(audioSeconds: 2), priceList: .bundled)
        #expect(shortSend.billedAudioSeconds == 10 && shortSend.source == .priceList)
        #expect(abs(shortSend.costInDollars - 10.0 / 3600 * 0.04) < 1e-12)
        #expect(SpeechServicePricing.price(groqTurbo.report(audioSeconds: 30), priceList: .bundled).billedAudioSeconds == 30)
    }

    @Test func speechIsPricedPerHourAndVoicePerMillionCharacters() throws {
        let openAILive = SpeechServiceUsageTarget(layer: .speechToText, providerIdentity: .service(.openAI), modelIdentifier: "gpt-live-transcribe")
        #expect(abs(SpeechServicePricing.price(openAILive.report(audioSeconds: 60), priceList: .bundled).costInDollars - 0.017) < 1e-9)
        let openAIVoice = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1"))
        #expect(abs(SpeechServicePricing.price(openAIVoice.report(characters: 1_000_000), priceList: .bundled).costInDollars - 15) < 1e-9)
    }

    @Test func onThisMacIsFreeAndUnknownServicesWaitForAPrice() throws {
        let kokoro = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "http://localhost:8880/v1", modelName: "kokoro"))
        #expect(SpeechServicePricing.price(kokoro.report(characters: 500), priceList: .bundled)
            == SpeechServicePricedSend(costInDollars: 0, billedAudioSeconds: 0, source: .onThisMac))
        let miniTTS = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-4o-mini-tts"))
        #expect(SpeechServicePricing.price(miniTTS.report(characters: 500), priceList: .bundled).source == .unknown)
    }

    @Test func speechAddressesGroupByHost() {
        #expect(UsageProviderIdentity.forSpeechEndpoint(baseURL: "HTTPS://API.OpenAI.com/v1/") == .service(.openAI))
        #expect(UsageProviderIdentity.forSpeechEndpoint(baseURL: "https://api.groq.com/openai/v1/audio/transcriptions") == .service(.groq))
        #expect(UsageProviderIdentity.forSpeechEndpoint(baseURL: "http://localhost:8000/v1") == .onThisMac)
        #expect(UsageProviderIdentity.forSpeechEndpoint(baseURL: "http://192.168.1.20:8000/v1") == .customHost("192.168.1.20"))
        #expect(UsageProviderIdentity.forSpeechEndpoint(baseURL: "not an address") == nil)
    }

    @Test func sendsAddUpPerDayServiceAndModel() throws {
        let (speechLedger, _) = temporarySpeechLedger()
        let transcribe = try #require(SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-transcribe"))
        let scribe = SpeechServiceUsageTarget(layer: .speechToText, providerIdentity: .service(.elevenLabs), modelIdentifier: "scribe_v3")
        speechLedger.record(transcribe.report(audioSeconds: 30))
        speechLedger.record(transcribe.report(audioSeconds: 45))
        speechLedger.record(scribe.report(audioSeconds: 10))
        #expect(speechLedger.entries.count == 2)
        let transcribeEntry = try #require(speechLedger.entries.first { $0.modelIdentifier == "gpt-transcribe" })
        #expect(transcribeEntry.totals.sends == 2)
        #expect(transcribeEntry.totals.audioSeconds == 75)
        #expect(transcribeEntry.totals.characters == 0)
        #expect(abs(transcribeEntry.totals.costInDollars - 75.0 / 3600 * 0.27) < 1e-12)
        #expect(transcribeEntry.pricingSource == .priceList)
    }

    @Test func aPriceTheUserSetIsUsedForAnUnpricedSpeechService() throws {
        let (speechLedger, _) = temporarySpeechLedger()
        let lanWhisper = try #require(SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "http://192.168.1.20:8000/v1", modelName: "whisper-large-v3"))
        let lanVoice = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "http://192.168.1.20:8880/v1", modelName: "kokoro"))
        speechLedger.record(lanWhisper.report(audioSeconds: 1_800))
        speechLedger.record(lanVoice.report(characters: 2_000_000))
        #expect(speechLedger.spendItems(userPricesByModelKey: [:]).allSatisfy { $0.costInDollars == nil })
        let userPrices = [
            UsageModelKey.speech(layer: .speechToText, providerIdentity: .customHost("192.168.1.20"), modelIdentifier: "whisper-large-v3"): 0.5,
            UsageModelKey.speech(layer: .voice, providerIdentity: .customHost("192.168.1.20"), modelIdentifier: "kokoro"): 10.0,
        ]
        let pricedCosts = speechLedger.spendItems(userPricesByModelKey: userPrices).compactMap(\.costInDollars).sorted()
        #expect(pricedCosts.count == 2 && abs(pricedCosts[0] - 0.25) < 1e-9 && abs(pricedCosts[1] - 20) < 1e-9)
    }

    @Test func speechUserPricesAreKeptApartFromModelPrices() {
        let userDefaults = UserDefaults(suiteName: "elfhub-tests-\(UUID().uuidString)")!
        SpeechServiceUserPrices.setPrice(0.5, forModelKey: "speechToText|custom:a.example|whisper", in: userDefaults)
        #expect(SpeechServiceUserPrices.all(in: userDefaults) == ["speechToText|custom:a.example|whisper": 0.5])
        #expect(LanguageModelUserPrices.all(in: userDefaults).isEmpty)
        SpeechServiceUserPrices.setPrice(nil, forModelKey: "speechToText|custom:a.example|whisper", in: userDefaults)
        #expect(SpeechServiceUserPrices.all(in: userDefaults).isEmpty)
    }

    @Test func speechUsageIsSavedReadBackAndReset() throws {
        let (speechLedger, storageDirectoryURL) = temporarySpeechLedger()
        let voice = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1"))
        speechLedger.record(voice.report(characters: 1_200))
        speechLedger.saveNow()
        let storageFileURL = storageDirectoryURL.appendingPathComponent(SpeechServiceUsageLedger.storageFileName)
        #expect(FileManager.default.fileExists(atPath: storageFileURL.path))

        let reopenedLedger = SpeechServiceUsageLedger(storageDirectoryURL: storageDirectoryURL)
        #expect(reopenedLedger.entries == speechLedger.entries)

        reopenedLedger.resetUsage()
        #expect(reopenedLedger.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storageFileURL.path))
        #expect(SpeechServiceUsageLedger(storageDirectoryURL: storageDirectoryURL).entries.isEmpty)
    }

    @Test func theTestHostNeverWritesTheRealSpeechUsageFile() {
        let sharedLedgerFolderPath = SpeechServiceUsageLedger.shared.storageFileURL.deletingLastPathComponent().path
        #expect(sharedLedgerFolderPath.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(!sharedLedgerFolderPath.contains("Application Support"))
        #expect(SpeechServiceUsageLedger.shared.storageFileURL.lastPathComponent == "speech-usage.json")
    }

    @Test func aProvidersSpendAddsItsModelsSpeechAndVoiceForTheDaysAsked() throws {
        let languageModelLedger = LanguageModelUsageLedger(
            storageDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-usage-tests-\(UUID().uuidString)")
        )
        let (speechLedger, _) = temporarySpeechLedger()
        let december5 = localNoon(year: 2026, month: 12, day: 5)
        let november30 = localNoon(year: 2026, month: 11, day: 30)

        let openAIModel = ProviderConfiguration(
            kind: .openAICompatible, displayName: "gpt-5.4", baseURL: "https://api.openai.com/v1", model: "gpt-5.4",
            supportsVision: true, presetIdentifier: "openai"
        )
        let xAIModel = ProviderConfiguration(
            kind: .openAICompatible, displayName: "grok-4.3", baseURL: "https://api.x.ai/v1", model: "grok-4.3",
            supportsVision: true, presetIdentifier: "xai"
        )
        languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000), webSearchCount: 0, configuration: openAIModel, category: .chat, date: december5
        )
        // Ten requests of 100,000 tokens: one 1M-token request would cross Grok's 200k long-prompt rate card.
        for _ in 1...10 {
            languageModelLedger.record(
                usage: LanguageModelUsage(inputTokens: 100_000), webSearchCount: 0, configuration: xAIModel, category: .chat, date: november30
            )
        }
        let transcribe = try #require(SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-transcribe"))
        let voice = try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1"))
        speechLedger.record(transcribe.report(audioSeconds: 3_600), date: december5)
        speechLedger.record(voice.report(characters: 1_000_000), date: december5)

        let items = languageModelLedger.spendItems(userPricesByModelKey: [:]) + speechLedger.spendItems(userPricesByModelKey: [:])
        let december = UsageSpendTotals.dollarsByProvider(items, fromDay: "2026-12-01", throughDay: "2026-12-31")
        #expect(abs((december[.service(.openAI)] ?? 0) - 17.77) < 1e-6)
        #expect(december[.service(.xAI)] == nil)
        let november30Totals = UsageSpendTotals.dollarsByProvider(items, fromDay: "2026-11-30", throughDay: "2026-11-30")
        #expect(abs((november30Totals[.service(.xAI)] ?? 0) - 1.25) < 1e-6)
    }

    @Test func unpricedItemsAddNothingAndLeaveTheirProviderOutOfTheTotals() {
        let items = [
            UsageSpendItem(day: "2026-12-05", providerIdentity: .customHost("a.example"), modelKey: "a", costInDollars: nil),
            UsageSpendItem(day: "2026-12-05", providerIdentity: .service(.groq), modelKey: "b", costInDollars: 1.5),
            UsageSpendItem(day: "2026-12-06", providerIdentity: .service(.groq), modelKey: "b", costInDollars: nil),
        ]
        let totals = UsageSpendTotals.dollarsByProvider(items, fromDay: "2026-12-01", throughDay: "2026-12-31")
        #expect(totals == [.service(.groq): 1.5])
    }
}

// MARK: - Voice characters

/// Answers a voice client's request with a fixed status, so no test reaches a voice service.
private final class CannedVoiceAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private let statusCode: Int
    private(set) var sentRequests: [URLRequest] = []

    init(statusCode: Int) { self.statusCode = statusCode }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        sentRequests.append(request)
        lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        return (Data([1, 2, 3]), response)
    }
}

@MainActor
struct VoiceUsageCountingTests {

    @Test func voiceServicesReportUnderTheirProvider() throws {
        #expect(SpeechServiceUsageTarget.elevenLabsVoice == SpeechServiceUsageTarget(layer: .voice, providerIdentity: .service(.elevenLabs), modelIdentifier: "eleven_flash_v2_5"))
        let elevenLabsSentence = SpeechServicePricing.price(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: "Hello there.".count), priceList: .bundled)
        #expect(abs(elevenLabsSentence.costInDollars - 12 * 40 / 1_000_000) < 1e-12)
        #expect(try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1")).providerIdentity == .service(.openAI))
        #expect(try #require(SpeechServiceUsageTarget.voiceEndpoint(baseURL: "http://localhost:8880/v1", modelName: "kokoro")).providerIdentity == .onThisMac)
    }

    @Test func appleVoiceCountsItsCharactersAsFree() async {
        let reports = CapturedSpeechUsageReports()
        let systemVoice = SystemSpeechSynthesisProvider(voiceIdentifierOverride: nil, usageReporter: reports.reporter)
        _ = try? await systemVoice.prepareSpeech(for: "Hi there.")
        #expect(reports.all == [SpeechServiceUsageTarget.onThisMac(.voice, modelIdentifier: "apple-on-device").report(characters: 9)])
    }

    @Test func anElevenLabsSentenceIsCountedOnlyWhenTheServiceAcceptsIt() async throws {
        let reports = CapturedSpeechUsageReports()
        let refusedAnswers = CannedVoiceAnswers(statusCode: 401)
        let refusedClient = ElevenLabsTTSClient(apiKey: "test-key", voiceIdentifier: "voice", usageReporter: reports.reporter, replacementRequestSender: refusedAnswers.send)
        await #expect(throws: Error.self) { _ = try await refusedClient.synthesizeSpeechAudio(for: "Hello there.") }
        #expect(reports.all.isEmpty)

        let acceptedAnswers = CannedVoiceAnswers(statusCode: 200)
        let acceptedClient = ElevenLabsTTSClient(apiKey: "test-key", voiceIdentifier: "voice", usageReporter: reports.reporter, replacementRequestSender: acceptedAnswers.send)
        let audio = try await acceptedClient.synthesizeSpeechAudio(for: "Hello there.")
        #expect(audio == Data([1, 2, 3]))
        #expect(acceptedAnswers.sentRequests.count == 1)
        #expect(reports.all == [SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 12)])
    }

    @Test func voiceCharactersAreCountedAsCodePointsSoNonLatinTextIsNotUndercounted() async throws {
        let devanagariSentence = "नमस्ते दुनिया।"
        // 8 grapheme clusters, but 14 code points: the larger count is what a per-character bill can't be under.
        #expect(devanagariSentence.count == 8)
        #expect(devanagariSentence.unicodeScalars.count == 14)
        let reports = CapturedSpeechUsageReports()
        let acceptedAnswers = CannedVoiceAnswers(statusCode: 200)
        let client = ElevenLabsTTSClient(apiKey: "test-key", voiceIdentifier: "voice", usageReporter: reports.reporter, replacementRequestSender: acceptedAnswers.send)
        _ = try await client.synthesizeSpeechAudio(for: devanagariSentence)
        #expect(reports.all == [SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 14)])
    }

    @Test func aSentenceStoppedAfterTheServiceAnsweredIsStillCounted() async {
        let reports = CapturedSpeechUsageReports()
        let acceptedAnswers = CannedVoiceAnswers(statusCode: 200)
        let client = ElevenLabsTTSClient(apiKey: "test-key", voiceIdentifier: "voice", usageReporter: reports.reporter, replacementRequestSender: acceptedAnswers.send)
        let stoppedTask = Task { () -> Data in
            // Stopped while the request is in flight: the answer still arrives, cancellation is seen after it.
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.synthesizeSpeechAudio(for: "Hello there.")
        }
        _ = try? await stoppedTask.value
        #expect(reports.all == [SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 12)])
    }

    @Test func anOpenAICompatibleSentenceIsCountedUnderItsHost() async throws {
        let reports = CapturedSpeechUsageReports()
        let openAIAnswers = CannedVoiceAnswers(statusCode: 200)
        let openAIClient = OpenAICompatibleSpeechClient(
            baseURL: "https://api.openai.com/v1", apiKey: "test-key", modelName: "tts-1", voiceName: "alloy",
            usageReporter: reports.reporter, replacementRequestSender: openAIAnswers.send
        )
        _ = try await openAIClient.synthesizeSpeechAudio(for: "Good morning.")
        let localAnswers = CannedVoiceAnswers(statusCode: 200)
        let localClient = OpenAICompatibleSpeechClient(
            baseURL: "http://localhost:8880/v1", apiKey: nil, modelName: "kokoro", voiceName: "af",
            usageReporter: reports.reporter, replacementRequestSender: localAnswers.send
        )
        _ = try await localClient.synthesizeSpeechAudio(for: "Hi.")
        let refusedAnswers = CannedVoiceAnswers(statusCode: 500)
        let refusedClient = OpenAICompatibleSpeechClient(
            baseURL: "https://api.openai.com/v1", apiKey: "test-key", modelName: "tts-1", voiceName: "alloy",
            usageReporter: reports.reporter, replacementRequestSender: refusedAnswers.send
        )
        _ = try? await refusedClient.synthesizeSpeechAudio(for: "Never counted.")

        #expect(reports.all == [
            SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "tts-1")!.report(characters: 13),
            SpeechServiceUsageTarget.voiceEndpoint(baseURL: "http://localhost:8880/v1", modelName: "kokoro")!.report(characters: 3),
        ])
        // The bytes sent are the request the client always built.
        let sentOpenAIRequest = try #require(openAIAnswers.sentRequests.first)
        #expect(sentOpenAIRequest.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
    }
}
