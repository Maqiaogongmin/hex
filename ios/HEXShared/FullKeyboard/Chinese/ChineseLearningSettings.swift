import Foundation

/// Learn how I type's Chinese side, in the shared App Group.
///
/// It is the same switch as Settings › Privacy › Learn how I type, not a second learning
/// setting: while the Chinese keyboard experiment and that switch are both on, librime keeps
/// the pinyin words you pick in its user dictionary. Turning the switch off starts the engine
/// in a temporary directory, so nothing carries over to the next launch.
///
/// Delete what Hex learned bumps `resetGeneration` and wakes the keyboard with a Darwin
/// notification. Only the process that owns the Rime engine may delete its open LevelDB:
/// it finalizes, removes the `.userdb` files and initializes again (`PinyinEngine`). The app
/// never deletes the database itself.
nonisolated struct ChineseLearningSettings {
    static let resetGenerationKey = "experiments.chineseLearning.resetGeneration"
    /// The generation this keyboard process has already cleared, kept in the extension's own
    /// defaults so it survives a restart even when the App Group isn't writable.
    static let appliedGenerationKey = "chineseLearning.appliedResetGeneration"
    static let darwinNotification = "anomaly.hex.mobile.keyboard.chineseLearningReset"
    static let resetNotification = Notification.Name("ChineseLearningSettings.reset")

    private let defaults: UserDefaults?
    private let appliedDefaults: UserDefaults

    init(
        defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup),
        appliedDefaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.appliedDefaults = appliedDefaults
    }

    /// The same switch as Settings › Privacy › Learn how I type, only while the Chinese
    /// keyboard is offered. No separate Chinese learning switch exists.
    var isEnabled: Bool {
        ChineseKeyboardExperiment.isEnabled(in: defaults)
            && TypingJournalSettings(defaults: defaults).isEnabled
    }

    var resetGeneration: Int {
        defaults?.integer(forKey: Self.resetGenerationKey) ?? 0
    }

    var appliedResetGeneration: Int {
        appliedDefaults.integer(forKey: Self.appliedGenerationKey)
    }

    /// Delete what Hex learned ran since this keyboard last cleared its user dictionary.
    var needsReset: Bool {
        resetGeneration > appliedResetGeneration
    }

    /// A `hex.userdb` is on disk, even if the Chinese keyboard experiment was turned off
    /// since: Delete what Hex learned must still be able to clear it.
    var hasStoredUserDictionary: Bool {
        let directory = Self.persistentUserDirectory
        return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .contains { $0.lastPathComponent.contains(".userdb") }
    }

    func markResetApplied() {
        appliedDefaults.set(resetGeneration, forKey: Self.appliedGenerationKey)
    }

    /// Delete what Hex learned: bump the generation another process compares against, then wake
    /// a running keyboard. The generation is a generation, not a timestamp, so a process that
    /// restarts can tell what it already applied.
    func requestReset() {
        defaults?.set(resetGeneration + 1, forKey: Self.resetGenerationKey)
        NotificationCenter.default.post(name: Self.resetNotification, object: nil)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.darwinNotification as CFString),
            nil,
            nil,
            true
        )
    }

    /// Forwards the App Group's Darwin notification to `resetNotification`, once per process.
    static func forwardResets() {
        _ = resetForwarder
    }

    private static let resetForwarder: Void = {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: ChineseLearningSettings.resetNotification, object: nil)
                }
            },
            darwinNotification as CFString,
            nil,
            .deliverImmediately
        )
    }()

    /// Where librime keeps the user dictionary while learning is on: the App Group's
    /// `Library/Application Support/Rime`, or the process's own Application Support when the
    /// group can't be written (an unsigned simulator build, or no Full Access on an iPhone).
    static var persistentUserDirectory: URL {
        let manager = FileManager.default
        if let group = manager.containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup) {
            let directory = group.appendingPathComponent("Library/Application Support/Rime", isDirectory: true)
            if makeWritable(directory) { return directory }
        }
        let fallback = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rime", isDirectory: true)
        _ = makeWritable(fallback)
        return fallback
    }

    /// While learning is off: a temporary directory whose `.userdb` `PinyinEngine` removes at
    /// each start, so a session never learns from the last one.
    static var temporaryUserDirectory: URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Rime-LearningOff", isDirectory: true)
        _ = makeWritable(directory)
        return directory
    }

    var userDirectory: URL {
        isEnabled ? Self.persistentUserDirectory : Self.temporaryUserDirectory
    }

    private static func makeWritable(_ directory: URL) -> Bool {
        let manager = FileManager.default
        guard (try? manager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return false
        }
        return manager.isWritableFile(atPath: directory.path)
    }
}
