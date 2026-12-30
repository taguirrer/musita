import CryptoKit
import DictationCore
import Foundation

/// The key the dictations kept for training are encrypted with, in the login Keychain, as
/// base64 text.
///
/// It is read and written with macOS's `security` tool, not from the app's own code. The
/// Keychain remembers which program may use a key, and an app signed without an Apple team is
/// a new program each time it is built: every update made macOS ask for the password again, and
/// until someone answered, no recording was kept. `security` is always the same program, and
/// the training scripts read the key with it too. The price is that anything running as this
/// user can ask it for the key: it protects the recordings on a copied disk or in another
/// account, not from the user's own programs.
///
/// Off the main thread only: macOS may ask the user (once, for a key an earlier version made).
enum VoiceKey {
    static let service = "io.github.taguirrer.musita.voice"
    static let account = "training-audio"
    /// Where it was when the app had its former name.
    private static let formerService = FormerName.bundleID + ".voice"
    /// What `security` exits with when there is no such item.
    private static let notFound: Int32 = 44

    /// The key, made and stored the first time it is asked for. Nil if the Keychain won't give it.
    static func get() -> SymmetricKey? {
        for place in [service, formerService] {
            let (status, output) = security(["find-generic-password", "-s", place, "-a", account, "-w"])
            if status == 0 {
                let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let raw = Data(base64Encoded: text), raw.count == 32 else {
                    Log.error("voice: what the Keychain holds isn't a key")
                    return nil
                }
                let key = SymmetricKey(data: raw)
                // If it can't be stored under this name, it is still found under the former one.
                if place != service { _ = store(key) }
                return key
            }
            // Only when it isn't there: a new key would leave the recordings made with it unreadable.
            guard status == notFound else {
                Log.error("voice: can't read the key from the Keychain (\(status))")
                return nil
            }
        }
        let key = VoiceStore.newKey()
        return store(key) ? key : nil
    }

    /// The one of the voice made from the user's that reads aloud (`OwnVoiceReader`). It has its
    /// own, so deleting the recordings' leaves it. It is made with the voice, not here.
    static func readingVoice() -> SymmetricKey? {
        let (status, output) = security(["find-generic-password", "-s", "io.github.taguirrer.musita.reading-voice", "-a", "voice", "-w"])
        guard status == 0, let raw = Data(base64Encoded: output.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32 else {
            Log.error("voice: no key for the reading voice (\(status))")
            return nil
        }
        return SymmetricKey(data: raw)
    }

    private static func store(_ key: SymmetricKey) -> Bool {
        let text = key.withUnsafeBytes { Data($0) }.base64EncodedString()
        // As a command on its input: arguments can be seen by every program on the Mac.
        _ = security(["-i"], input: """
        add-generic-password -s "\(service)" -a "\(account)" -l "Musita – training audio key" -w "\(text)"

        """)
        // It doesn't say whether a command on its input failed: read it back.
        let stored = security(["find-generic-password", "-s", service, "-a", account, "-w"])
        guard stored.output.trimmingCharacters(in: .whitespacesAndNewlines) == text else {
            Log.error("voice: can't store a key in the Keychain (\(stored.status))")
            return false
        }
        return true
    }

    /// Without the key, recordings that somehow survived can't be read.
    static func delete() {
        for place in [service, formerService] { _ = security(["delete-generic-password", "-s", place, "-a", account]) }
    }

    private static func security(_ arguments: [String], input: String? = nil) -> (status: Int32, output: String) {
        let process = Process(), output = Pipe(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try? stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
