import Foundation
import Testing
@testable import DictationCore

@Suite struct PerformanceTests {
    private let modest = MachineProfile(chip: "Apple M1", memoryGB: 8, performanceCores: 4)
    private let middling = MachineProfile(chip: "Apple M2", memoryGB: 16, performanceCores: 4)
    private let powerful = MachineProfile(chip: "Apple M4 Max", memoryGB: 64, performanceCores: 12)

    private func setup(engine: String = "Cohere Transcribe", learn: Bool = true, matchNames: Bool = false,
                       whisperModel: String? = nil, language: String? = "es") -> PerformanceAdvisor.Setup {
        PerformanceAdvisor.Setup(engine: engine, cohereInstalled: true,
                                 whisperModels: ["ggml-large-v3-turbo.bin", "ggml-large-v3.bin"], whisperModel: whisperModel,
                                 language: language, learn: learn, matchNames: matchNames, languageModelAvailable: true)
    }

    private func waits(_ seconds: Double, choosing: Double = 0, count: Int = 10, engine: String = "Cohere Transcribe") -> LatencySummary {
        LatencySummary((0..<count).map { _ in
            LatencySample(engine: engine, audioSeconds: 5, waitSeconds: seconds, choosingSeconds: choosing)
        })
    }

    @Test func summaryUsesMedians() {
        let summary = LatencySummary([0.2, 0.3, 0.4, 0.5, 9.0].map {
            LatencySample(engine: "x", audioSeconds: 1, waitSeconds: $0)
        })
        #expect(summary.medianWait == 0.4)
        #expect(summary.isEnough)
        #expect(summary.medianChoosing == 0)
    }

    @Test func logKeepsEachEngineApart() {
        let log = PerformanceLog(url: nil)
        for _ in 0..<6 { log.add(LatencySample(engine: "Whisper large-v3", audioSeconds: 5, waitSeconds: 2)) }
        log.add(LatencySample(engine: "Cohere Transcribe", audioSeconds: 5, waitSeconds: 0.2))
        #expect(log.summary(engine: "Whisper large-v3").count == 6)
        #expect(log.summary(engine: "Cohere Transcribe").count == 1)
        #expect(!log.summary(engine: "Cohere Transcribe").isEnough)
    }

    @Test func hardwareDecidesUntilThereAreTimings() {
        let advice = PerformanceAdvisor.advise(setup(), summary: waits(0.2, count: 2), machine: modest)
        #expect(!advice.measured)
        #expect(advice.tier == .light)
        #expect(PerformanceAdvisor.advise(setup(), summary: waits(0.2, count: 2), machine: powerful).tier == .full)
    }

    @Test func timingsOverruleTheHardware() {
        let advice = PerformanceAdvisor.advise(setup(matchNames: true), summary: waits(2.4), machine: powerful)
        #expect(advice.measured)
        #expect(advice.tier == .light)
        #expect(advice.suggestions.map(\.id).contains("matchNames.off"))
    }

    @Test func slowWhisperLargeIsToldToUseTurboAndCohere() {
        let ids = PerformanceAdvisor.advise(setup(engine: "Whisper large-v3", whisperModel: "ggml-large-v3.bin"),
                                            summary: waits(2.0), machine: middling).suggestions.map(\.id)
        #expect(ids.contains("whisper.turbo"))
        #expect(ids.contains("engine.cohere"))
        #expect(ids.allSatisfy { !$0.hasSuffix(".on") })
    }

    @Test func catalanStaysOnWhisper() {
        let ids = PerformanceAdvisor.advise(setup(engine: "Whisper large-v3-turbo", language: "ca"),
                                            summary: waits(2.0), machine: middling).suggestions.map(\.id)
        #expect(!ids.contains("engine.cohere"))
    }

    @Test func lowMemoryCohereTriesLighterWhisper() {
        let ids = PerformanceAdvisor.advise(setup(), summary: waits(2.0), machine: modest).suggestions.map(\.id)
        #expect(ids == ["engine.whisper"])
    }

    @Test func slowLanguageModelIsSwitchedOffEvenWhenTranscribingIsFast() {
        let ids = PerformanceAdvisor.advise(setup(matchNames: true), summary: waits(0.5, choosing: 1.8), machine: powerful)
            .suggestions.map(\.id)
        #expect(ids == ["matchNames.off"])
    }

    @Test func fastMacGetsMoreFeatures() {
        let off = PerformanceAdvisor.advise(setup(learn: false), summary: waits(0.3), machine: powerful)
        #expect(off.tier == .full)
        #expect(off.suggestions.map(\.id) == ["learn.on"])
        #expect(off.suggestions.allSatisfy { !$0.speedsUp })

        let on = PerformanceAdvisor.advise(setup(), summary: waits(0.3), machine: powerful)
        #expect(on.suggestions.map(\.id) == ["matchNames.on"])

        let whisper = PerformanceAdvisor.advise(setup(engine: "Whisper large-v3-turbo", matchNames: true),
                                                summary: waits(0.3, engine: "Whisper large-v3-turbo"), machine: powerful)
        #expect(whisper.suggestions.map(\.id) == ["whisper.large"])
    }

    @Test func balancedMacIsLeftAlone() {
        let advice = PerformanceAdvisor.advise(setup(), summary: waits(1.0), machine: middling)
        #expect(advice.tier == .balanced)
        #expect(advice.suggestions.isEmpty)
    }
}
