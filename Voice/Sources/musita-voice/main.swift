import Foundation
import MLX
import MLXAudioCore
import MLXAudioTTS

// `musita-voice <model folder>` says some pieces of text in a voice and exits. The voice and the text
// come through standard input and the sound goes out through standard output: nothing touches the disk.
// The app's side of this is `OwnVoice` in DictationCore, which says what goes through each.

struct Order: Decodable {
    struct Voice: Decodable { let codes: [[Int32]], who: [Float], text: [Int32] }
    let voice: Voice
    let pieces: [String]
}

// The library prints to standard output: only the sound goes there.
let out = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
dup2(open("/dev/null", O_WRONLY), STDOUT_FILENO)

/// The number of the piece, how many samples, and the samples. None says the piece is complete.
func send(_ piece: Int, _ samples: [Float]) throws {
    var frame = Data()
    for number in [UInt32(piece), UInt32(samples.count)] { withUnsafeBytes(of: number.littleEndian) { frame.append(contentsOf: $0) } }
    samples.withUnsafeBytes { frame.append(contentsOf: $0) }
    try out.write(contentsOf: frame)
}

let order = try JSONDecoder().decode(Order.self, from: FileHandle.standardInput.readDataToEndOfFile())
Memory.cacheLimit = 256 << 20
let model = try await Qwen3TTSModel.fromModelDirectory(URL(fileURLWithPath: CommandLine.arguments[1]))
let voice = Qwen3TTSModel.Qwen3TTSReferenceConditioning(
    speakerEmbedding: MLXArray(order.voice.who).reshaped(1, -1),
    referenceSpeechCodes: MLXArray(order.voice.codes.flatMap { $0 }).reshaped(1, order.voice.codes.count, -1),
    referenceTextTokenIDs: MLXArray(order.voice.text).reshaped(1, -1),
    resolvedLanguage: "spanish",
    codecLanguageID: 2054)

for (n, piece) in order.pieces.enumerated() {
    // As many as the slowest reading takes: now and then it wouldn't know to stop.
    let how = GenerateParameters(maxTokens: Int(1.8 * Double(piece.count)) + 60, temperature: 0.8, topP: 1, repetitionPenalty: 1.05)
    for try await event in model.generateStream(text: piece, conditioning: voice, generationParameters: how, streamingInterval: 0.32) {
        if case .audio(let part) = event { try send(n, part.asArray(Float.self)) }
    }
    try send(n, [])
}
