import Foundation
import Testing
@testable import elfhub

@MainActor
struct SpeechLayerUsageIdentityTests {
    private let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!

    @Test func speechToTextIdentityMatchesWhereItsSendsAreCounted() {
        #expect(SpeechLayerUsageIdentity.speechToText(.assemblyAI, whisperBaseURL: "") == SpeechServiceUsageTarget.assemblyAIStream.providerIdentity)
        #expect(SpeechLayerUsageIdentity.speechToText(.openAILive, whisperBaseURL: "") == SpeechServiceUsageTarget.openAILiveStream.providerIdentity)
        #expect(SpeechLayerUsageIdentity.speechToText(.elevenLabsScribe, whisperBaseURL: "") == SpeechServiceUsageTarget.elevenLabsScribeBatch.providerIdentity)
        let groqWhisper = "https://api.groq.com/openai/v1"
        #expect(SpeechLayerUsageIdentity.speechToText(.openAICompatibleWhisper, whisperBaseURL: groqWhisper)
            == SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: groqWhisper, modelName: "whisper-large-v3-turbo")?.providerIdentity)
        #expect(SpeechLayerUsageIdentity.speechToText(.openAICompatibleWhisper, whisperBaseURL: "http://localhost:8000/v1") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.speechToText(.openAICompatibleWhisper, whisperBaseURL: "http://192.168.1.20:8000/v1") == .customHost("192.168.1.20"))
        #expect(SpeechLayerUsageIdentity.speechToText(.openAICompatibleWhisper, whisperBaseURL: "not an address") == nil)
        #expect(SpeechLayerUsageIdentity.speechToText(.appleOnDevice, whisperBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.speechToText(.onDeviceModel, whisperBaseURL: "") == .onThisMac)
    }

    @Test func voiceIdentityMatchesWhereItsCharactersAreCounted() {
        #expect(SpeechLayerUsageIdentity.voice(.elevenLabs, openAICompatibleSpeechBaseURL: "") == SpeechServiceUsageTarget.elevenLabsVoice.providerIdentity)
        let openAIVoice = "https://api.openai.com/v1"
        #expect(SpeechLayerUsageIdentity.voice(.openAICompatibleSpeech, openAICompatibleSpeechBaseURL: openAIVoice)
            == SpeechServiceUsageTarget.voiceEndpoint(baseURL: openAIVoice, modelName: "gpt-4o-mini-tts")?.providerIdentity)
        #expect(SpeechLayerUsageIdentity.voice(.system, openAICompatibleSpeechBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.voice(.onDeviceModel, openAICompatibleSpeechBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.voice(.off, openAICompatibleSpeechBaseURL: "") == nil)
    }

    @Test func anElfsOwnVoiceIsCheckedUnderItsService() {
        #expect(SpeechLayerUsageIdentity.voice(.elevenLabs(voiceIdentifier: nil), mainMode: .system, openAICompatibleSpeechBaseURL: "") == .service(.elevenLabs))
        #expect(SpeechLayerUsageIdentity.voice(.sameAsMain, mainMode: .elevenLabs, openAICompatibleSpeechBaseURL: "") == .service(.elevenLabs))
        #expect(SpeechLayerUsageIdentity.voice(.sameAsMain, mainMode: .system, openAICompatibleSpeechBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.voice(.off, mainMode: .elevenLabs, openAICompatibleSpeechBaseURL: "") == nil)
        #expect(SpeechLayerUsageIdentity.voice(.system(voiceIdentifier: nil), mainMode: .elevenLabs, openAICompatibleSpeechBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.voice(.onDeviceModel(voiceIdentifier: nil), mainMode: .elevenLabs, openAICompatibleSpeechBaseURL: "") == .onThisMac)
        #expect(SpeechLayerUsageIdentity.voice(.openAICompatible(voiceName: nil), mainMode: .system, openAICompatibleSpeechBaseURL: "https://api.openai.com/v1") == .service(.openAI))
    }

    /// ElevenLabs at its $1 limit through 10,000 voice characters ($1.00 at the test price).
    private func makeFixtureWithElevenLabsAtItsLimit() -> (gate: SpendLimitGate, cleanUp: () -> Void) {
        let fixture = makeSpendLimitTestGate(today: today)
        fixture.store.setLimit(1, for: .provider(.service(.elevenLabs)))
        fixture.speechLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 10_000), date: today)
        return (fixture.gate, fixture.cleanUp)
    }

    @Test func aPaidSpeechServiceAtItsLimitIsRefusedAtKeyDown() {
        let fixture = makeFixtureWithElevenLabsAtItsLimit()
        defer { fixture.cleanUp() }
        guard case .stopped(let error) = fixture.gate.checkSpeechToText(.elevenLabsScribe, whisperBaseURL: "") else {
            Issue.record("not stopped")
            return
        }
        #expect(error.speechToTextRefusal == "ElevenLabs is at its spend limit, so speech-to-text is off. raise it in Settings")
        #expect(fixture.gate.checkVoice(.service(.elevenLabs)) != .allowed)
    }

    @Test func onDeviceSpeechIsNeverRefused() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(1, for: .total)
        fixture.speechLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 10_000), date: today)
        #expect(fixture.gate.checkVoice(.service(.elevenLabs)) != .allowed)
        #expect(fixture.gate.checkSpeechToText(.appleOnDevice, whisperBaseURL: "") == .allowed)
        #expect(fixture.gate.checkSpeechToText(.onDeviceModel, whisperBaseURL: "") == .allowed)
        #expect(fixture.gate.checkSpeechToText(.openAICompatibleWhisper, whisperBaseURL: "http://localhost:8000/v1") == .allowed)
        #expect(fixture.gate.checkVoice(.onThisMac) == .allowed)
        #expect(fixture.gate.checkVoice(nil) == .allowed)
    }

    @Test func aSpeechToTextAddressThatIsNotAnAddressSendsNothingSoIsNotRefused() {
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(1, for: .total)
        fixture.speechLedger.record(SpeechServiceUsageTarget.elevenLabsVoice.report(characters: 10_000), date: today)
        #expect(fixture.gate.checkSpeechToText(.openAICompatibleWhisper, whisperBaseURL: "not an address") == .allowed)
    }

    @Test func thePillLinesComeFromTheCheckOrAreNil() {
        let fixture = makeFixtureWithElevenLabsAtItsLimit()
        defer { fixture.cleanUp() }
        #expect(SpendLimitCheck.allowed.speechToTextRefusalPillText == nil)
        #expect(SpendLimitCheck.allowed.voiceSkippedPillText == nil)
        let stoppedCheck = fixture.gate.checkVoice(.service(.elevenLabs))
        #expect(stoppedCheck.speechToTextRefusalPillText == "ElevenLabs is at its spend limit, so speech-to-text is off. raise it in Settings")
        #expect(stoppedCheck.voiceSkippedPillText == "not spoken: ElevenLabs is at its spend limit")
    }
}
