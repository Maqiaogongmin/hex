// Adapted from VoiceKey (https://github.com/J3n5en/voicekey)
// Copyright 2026 VoiceKey contributors, Apache License 2.0.
// Changed for Hex: the Rime data comes from `ChineseRimeResources` instead of `Bundle.module`,
// and the schemas are Hex's `hex` / `hex_t9`.

import Foundation
import Rime

enum PinyinError: Error, Equatable {
    case missingData
    case versionMismatch(engine: String, data: String)
}

/// The process's single Rime instance. The dictionary is read-only inside the bundle; the
/// writable user directory keeps the user dictionary that Learn how I type learns.
@MainActor
final class PinyinEngine {
    static private(set) var shared: PinyinEngine?
    /// Learning on: the App Group, or the process's own Application Support without it.
    /// Learning off: a temporary directory cleared at every start.
    static var defaultUserDirectory: URL {
        ChineseLearningSettings().userDirectory
    }

    let api: RimeApi = rime_get_api().pointee
    let userDirectory: URL
    let version: String
    private var traits = RimeTraits()
    private var generation = 0

    /// Starts once, then returns the same instance; a different `userDirectory` restarts it.
    static func start(userDirectory: URL? = nil) throws -> PinyinEngine {
        let desired = userDirectory ?? defaultUserDirectory
        if let engine = shared {
            if engine.userDirectory.standardizedFileURL != desired.standardizedFileURL {
                engine.finalize()
                shared = nil
            } else {
                return engine
            }
        }
        let engine = try PinyinEngine(userDirectory: desired)
        shared = engine
        return engine
    }

    private init(userDirectory: URL) throws {
        guard let data = ChineseRimeResources.rimeDataURL else { throw PinyinError.missingData }
        version = api.get_version().map { String(cString: $0) } ?? ""
        let stamp = (try? String(contentsOf: data.appendingPathComponent("VERSION"), encoding: .utf8)) ?? ""
        guard stamp.hasPrefix("librime \(version) ") else {
            throw PinyinError.versionMismatch(engine: version, data: stamp)
        }
        // Learning off: never carry a user dictionary from an earlier launch.
        if userDirectory.standardizedFileURL == ChineseLearningSettings.temporaryUserDirectory.standardizedFileURL {
            Self.removeUserData(at: userDirectory)
        }
        self.userDirectory = userDirectory
        try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        let c = { (string: String) in UnsafePointer(strdup(string)) }
        traits.data_size = Int32(MemoryLayout<RimeTraits>.size - MemoryLayout<Int32>.size)
        traits.shared_data_dir = c(data.path)
        traits.prebuilt_data_dir = c(data.appendingPathComponent("build").path)
        traits.user_data_dir = c(userDirectory.path)
        traits.staging_dir = c(userDirectory.appendingPathComponent("build").path)
        traits.distribution_name = c("Hex")
        traits.distribution_code_name = c("hex")
        traits.distribution_version = c("1")
        traits.app_name = c("rime.hex")
        traits.min_log_level = 3
        Self.setupOnce(api, &traits)
        api.initialize(&traits)
    }

    private static var didSetup = false

    private static func setupOnce(_ api: RimeApi, _ traits: inout RimeTraits) {
        guard !didSetup else { return }
        didSetup = true
        api.setup(&traits)
    }

    private func finalize() {
        api.finalize()
        generation += 1
    }

    /// Clears learning: finalize, delete the `.userdb` files, initialize. The next session
    /// rebuilds itself. Only the process that owns the engine may delete its open database, so
    /// the app never removes a `.userdb` itself (`ChineseLearningSettings.requestReset()`).
    func clearLearning() {
        finalize()
        Self.removeUserData(at: userDirectory)
        Self.removeUserData(at: ChineseLearningSettings.persistentUserDirectory)
        Self.removeUserData(at: ChineseLearningSettings.temporaryUserDirectory)
        api.initialize(&traits)
    }

    /// Clears learning from a caller that may not own an engine: this process's engine if it
    /// has one, else the stored `.userdb` files (no database is open then).
    static func clearStoredLearning() {
        if let shared {
            shared.clearLearning()
        } else {
            removeUserData(at: ChineseLearningSettings.persistentUserDirectory)
            removeUserData(at: ChineseLearningSettings.temporaryUserDirectory)
        }
    }

    private static func removeUserData(at directory: URL) {
        let manager = FileManager.default
        for file in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.contains(".userdb") {
            try? manager.removeItem(at: file)
        }
    }

    func session(
        _ id: inout RimeSessionId,
        generation stamp: inout Int,
        schema: String
    ) -> RimeSessionId {
        if stamp != generation || id == 0 || !api.find_session(id) {
            id = api.create_session()
            _ = api.select_schema(id, schema)
            stamp = generation
        }
        return id
    }
}
