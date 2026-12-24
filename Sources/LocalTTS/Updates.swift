import AppKit
import Foundation
import Observation
import Sparkle

struct AppVersion: Equatable, Sendable {
    let short: String
    let build: String

    var display: String {
        build.isEmpty ? short : "\(short) (\(build))"
    }

    static func from(_ bundle: Bundle = .main) -> AppVersion {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AppVersion(
            short: (short?.isEmpty == false ? short! : "0.1.0"),
            build: (build?.isEmpty == false ? build! : "1")
        )
    }
}

@MainActor
protocol UpdateBackend: AnyObject {
    var isConfigured: Bool { get }
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var availableVersion: String? { get }
    var onChange: (() -> Void)? { get set }
    func checkForUpdates()
}

/// Offline preference-backed updater used by unit tests and unsigned source builds
/// that have not been stamped with a Sparkle EdDSA public key.
@MainActor
final class LocalUpdates: UpdateBackend {
    static let automaticChecksKey = "SUEnableAutomaticChecks"
    static let automaticDownloadsKey = "SUAutomaticallyUpdate"

    private let defaults: UserDefaults
    var isConfigured: Bool
    var canCheckForUpdates: Bool { didSet { onChange?() } }
    var availableVersion: String? { didSet { onChange?() } }
    var onChange: (() -> Void)?
    var onCheck: (() -> Void)?

    var automaticallyChecksForUpdates: Bool {
        didSet {
            defaults.set(automaticallyChecksForUpdates, forKey: Self.automaticChecksKey)
            if !automaticallyChecksForUpdates && automaticallyDownloadsUpdates {
                automaticallyDownloadsUpdates = false
            }
            onChange?()
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        didSet {
            defaults.set(automaticallyDownloadsUpdates, forKey: Self.automaticDownloadsKey)
            onChange?()
        }
    }

    init(defaults: UserDefaults = .standard, configured: Bool = false) {
        self.defaults = defaults
        self.isConfigured = configured
        self.canCheckForUpdates = configured
        defaults.register(defaults: [
            Self.automaticChecksKey: true,
            Self.automaticDownloadsKey: false
        ])
        automaticallyChecksForUpdates = defaults.bool(forKey: Self.automaticChecksKey)
        automaticallyDownloadsUpdates = automaticallyChecksForUpdates && defaults.bool(forKey: Self.automaticDownloadsKey)
    }

    func checkForUpdates() {
        guard isConfigured, canCheckForUpdates else { return }
        onCheck?()
    }
}

/// Live Sparkle 2 updater for signed macOS app bundles.
/// Background checks use gentle reminders so updates never steal focus from
/// ChatGPT or Antigravity; only explicit clicks bring Sparkle's dialog forward.
@MainActor
final class SparkleUpdates: NSObject, UpdateBackend, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController!
    private var observations: [NSKeyValueObservation] = []
    private(set) var availableVersion: String?
    var onChange: (() -> Void)?

    var isConfigured: Bool { true }
    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            if !newValue && controller.updater.automaticallyDownloadsUpdates {
                controller.updater.automaticallyDownloadsUpdates = false
            }
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    static func isValidConfiguration(in bundle: Bundle = .main) -> Bool {
        guard bundle.bundleURL.pathExtension == "app" else { return false }
        guard let feed = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: feed),
            url.scheme == "https",
            let host = url.host, !host.isEmpty else {
            return false
        }
        guard let key = (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let raw = Data(base64Encoded: key),
            raw.count == 32 else {
            return false
        }
        return true
    }

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.onChange?() }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.onChange?() }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.onChange?() }
            }
        ]
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    // MARK: - SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Never pop an update window over an active chat session.
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        MainActor.assumeIsolated {
            if handleShowingUpdate {
                NSApp.activate()
            } else {
                availableVersion = version
                onChange?()
            }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            availableVersion = nil
            onChange?()
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            availableVersion = nil
            onChange?()
        }
    }
}

@Observable @MainActor
final class AppUpdates {
    private let backend: any UpdateBackend
    private let bundle: Bundle
    private var syncing = false

    let version: AppVersion
    private(set) var isConfigured: Bool
    private(set) var canCheckForUpdates: Bool
    private(set) var availableVersion: String?

    var automaticallyChecksForUpdates: Bool {
        didSet {
            guard !syncing else { return }
            backend.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            syncFromBackend()
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        didSet {
            guard !syncing else { return }
            backend.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
            syncFromBackend()
        }
    }

    var onStateChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main, backend: (any UpdateBackend)? = nil) {
        let resolved = backend ?? LocalUpdates(defaults: defaults, configured: false)
        self.backend = resolved
        self.bundle = bundle
        self.version = AppVersion.from(bundle)
        self.isConfigured = resolved.isConfigured
        self.canCheckForUpdates = resolved.canCheckForUpdates
        self.availableVersion = resolved.availableVersion
        self.automaticallyChecksForUpdates = resolved.automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = resolved.automaticallyDownloadsUpdates
        resolved.onChange = { [weak self] in self?.syncFromBackend() }
    }

    static func live(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> AppUpdates {
        let backend: any UpdateBackend = SparkleUpdates.isValidConfiguration(in: bundle)
            ? SparkleUpdates()
            : LocalUpdates(defaults: defaults, configured: false)
        return AppUpdates(defaults: defaults, bundle: bundle, backend: backend)
    }

    func checkForUpdates() {
        backend.checkForUpdates()
    }

    func bundledDocumentURL(named relativePath: String) -> URL? {
        guard let root = bundle.resourceURL else { return nil }
        let url = root.appending(path: relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func syncFromBackend() {
        syncing = true
        defer { syncing = false }
        isConfigured = backend.isConfigured
        canCheckForUpdates = backend.canCheckForUpdates
        availableVersion = backend.availableVersion
        automaticallyChecksForUpdates = backend.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = backend.automaticallyDownloadsUpdates
        onStateChange?()
    }
}
