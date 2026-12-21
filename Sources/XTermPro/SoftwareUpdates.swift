import AppKit
import Sparkle
import SwiftUI

/// Sparkle can install a prepared update on normal quit. A relaunch veto alone
/// cannot cancel it. Explicitly skip *this installation* if the safety check fails.
@MainActor
private final class ProtectedUpdateDriver: SPUStandardUserDriver {
    weak var owner: SoftwareUpdates?

    override func showUpdateFound(
        with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        super.showUpdateFound(with: item, state: state) { [weak self] choice in
            if choice == .install, self?.owner?.safeToProceed() != true {
                reply(state.stage == .installing ? .skip : .dismiss)
            } else {
                reply(choice)
            }
        }
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let owner, let release = owner.available, owner.safeToProceed() else {
            reply(.skip)
            return
        }
        let panel = Dialog.alert(
            L("已准备好安装 v\(release.version)", "Ready to install v\(release.version)"),
            L(
                "更新包已验证，已创建本机加密恢复点。重新启动后，原有资料会保留。",
                "The update is verified. Your encrypted recovery point is ready and your data will stay in place."),
            icon: false)
        panel.addButton(withTitle: L("安装并重新启动", "Install and Restart"))
        panel.addButton(withTitle: L("稍后", "Later")).keyEquivalent = "\u{1b}"
        let confirmed = panel.runModal() == .alertFirstButtonReturn
        reply(confirmed && owner.safeToProceed() ? .install : .skip)
    }
}

@MainActor
final class SoftwareUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private unowned let studio: Studio
    private let defaults: UserDefaults
    private static let autoKey = "XTP.CheckForUpdatesDaily"
    private static let dateKey = "XTP.LastReleaseCheck"
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: Self.autoKey) }
    }
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var result: UpdateAvailability?
    @Published private(set) var issue: String?
    @Published private(set) var lastAttempt: Date?
    private var updater: SPUUpdater?
    private var recovery: (url: URL, revision: UUID, history: [UUID])?
    private(set) var isRestarting = false
    private(set) var preparingInstallation = false

    init(studio: Studio, defaults: UserDefaults = .standard) {
        self.studio = studio
        self.defaults = defaults
        automatic = defaults.bool(forKey: Self.autoKey)
        lastAttempt = defaults.object(forKey: Self.dateKey) as? Date
        super.init()
    }

    var available: UpdateRelease? {
        if case .available(let release) = result { return release }
        return nil
    }

    func due(at now: Date) -> Bool {
        guard automatic, !checking, !installing else { return false }
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= 86400 || lastAttempt > now
    }

    func tick() {
        guard due(at: Date()), Bundle.main.bundleIdentifier == "local.xtermpro.desktop" else { return }
        check(background: true)
    }

    func check(background: Bool = false) {
        guard !checking, !installing, !studio.store.isLocked else { return }
        checking = true
        issue = nil
        lastAttempt = Date()
        defaults.set(lastAttempt, forKey: Self.dateKey)
        Task { [weak self] in
            do {
                let status = try await ReleaseLookup.latest()
                guard let self else { return }
                result = status
                if background, automatic, let available, !studio.store.isLocked {
                    studio.current?.message(
                        L(
                            "发现 v\(available.version)，可在「设置 → 关于」更新。",
                            "v\(available.version) is available in Settings → About."), for: 10)
                }
            } catch {
                self?.result = nil
                self?.issue =
                    (error as? Failure)?.description
                    ?? L(
                        "暂时无法连接 GitHub，请检查网络后重试。", "Couldn’t reach GitHub. Check your connection and try again.")
            }
            self?.checking = false
        }
    }

    func install() {
        guard available != nil, !checking, !installing else { return }
        do {
            try studio.checkUpdateSafety()
            guard Bundle.main.bundleIdentifier == "local.xtermpro.desktop" else {
                throw Failure(L("请使用正式版应用安装更新。", "Install updates from the release app."))
            }
            issue = nil
            installing = true
            if updater == nil {
                let driver = ProtectedUpdateDriver(hostBundle: .main, delegate: nil)
                driver.owner = self
                let instance = SPUUpdater(
                    hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
                try instance.start()
                updater = instance
            }
            updater?.checkForUpdates()
        } catch {
            issue = error.localizedDescription
            installing = false
        }
    }

    // Automatic checks use only the metadata endpoint. Sparkle runs on explicit requests.
    func updater(_ updater: SPUUpdater, mayPerform check: SPUUpdateCheck) throws {
        guard installing, check == .updates else { throw Failure(L("请手动安装更新。", "Install updates manually.")) }
    }

    func feedURLString(for updater: SPUUpdater) -> String? { available?.feed }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws
    {
        guard installing, updateCheck == .updates, let release = available,
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            item.installationType == "application", !item.isDeltaUpdate,
            release.matches(
                version: item.displayVersionString, build: item.versionString, installedBuild: build,
                url: item.fileURL, length: item.contentLength)
        else { throw Failure(L("更新包与所选版本不符，已停止安装。", "The package does not match the selected version.")) }
        try studio.checkUpdateSafety()
    }

    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        preparingInstallation = true
    }

    fileprivate func safeToProceed(restarting: Bool = false) -> Bool {
        guard installing, available != nil else { return false }
        do {
            try ensureRecovery(restarting: restarting)
            return true
        } catch {
            stopRestart(error)
            return false
        }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        safeToProceed(restarting: true)
    }

    @discardableResult
    func ensureRecovery(restarting: Bool = false) throws -> URL {
        try studio.checkUpdateSafety()
        let revision = studio.store.data.revision
        let history = studio.journal.history.map(\.id)
        let copy: URL
        if let existing = recovery, existing.revision == revision, existing.history == history,
            let backup = try? ArchiveReader(url: existing.url, protection: .device(studio.store.secrets.logKey)),
            backup.snapshot.library.revision == revision
        {
            copy = existing.url
        } else {
            copy = try UpdateProtection.checkpoint(store: studio.store, history: studio.journal.history)
            recovery = (copy, revision, history)
        }
        if restarting { isRestarting = true }
        return copy
    }

    func stopRestart(_ error: Error) {
        isRestarting = false
        issue =
            (error as? Failure)?.description
            ?? L(
                "无法创建加密恢复点，已停止更新。请检查剩余空间和数据目录的写入权限。",
                "Update stopped. Couldn’t create a recovery point. Check disk space and data folder permissions.")
        if !studio.store.isLocked, let issue { studio.current?.message(issue, for: 10) }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: Error?) {
        if let error, issue == nil { issue = error.localizedDescription }
        recovery = nil
        preparingInstallation = false
        installing = false
        isRestarting = false
    }
}

struct UpdateIndicator: View {
    @ObservedObject var updates: SoftwareUpdates

    var body: some View {
        if let release = updates.available {
            Circle().fill(Color.hot).frame(width: 6, height: 6)
                .accessibilityLabel(L("可更新至 v\(release.version)", "Update available, v\(release.version)"))
        }
    }
}

struct UpdatePanel: View {
    @ObservedObject var updates: SoftwareUpdates
    @Binding var automatic: Bool

    private var status: String {
        if updates.checking { return L("正在检查更新…", "Checking for updates…") }
        if updates.installing { return L("正在准备更新…", "Preparing update…") }
        switch updates.result {
        case .current: return L("已是最新版本", "You’re up to date")
        case .ahead(let version): return L("本机版本高于公开版 v\(version)", "Newer than public release v\(version)")
        case .incomplete(let version):
            return L("v\(version) 的签名更新尚未就绪，请稍后重试。", "Signed update for v\(version) isn’t ready yet.")
        case .available(let release):
            return L("发现新版本", "Update available") + "  v\(release.version)  ·  " + bytes(Int64(release.size))
        case nil: return L("软件更新", "Software Update")
        }
    }

    var body: some View {
        Card {
            HStack(spacing: 12) {
                if updates.checking || updates.installing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(
                        systemName: updates.available == nil ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill"
                    )
                    .font(.system(size: 19)).foregroundStyle(Color.ice)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(status).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if let date = updates.lastAttempt, !updates.checking {
                        Text(L("上次检查  ", "Last checked  ") + date.stamp("yyyy-MM-dd HH:mm"))
                            .font(.caption).foregroundStyle(Color.muted)
                    }
                }
                Spacer(minLength: 0)
                Button(L("检查更新", "Check Now")) { updates.check() }.buttonStyle(
                    IceButton(primary: updates.available == nil)
                )
                .disabled(updates.checking || updates.installing)
                if updates.available != nil {
                    Button(L("更新…", "Update…")) { updates.install() }.buttonStyle(IceButton(primary: true))
                        .disabled(updates.checking || updates.installing)
                }
            }
            if let issue = updates.issue { Hint(issue, warning: true) }
            Hairline()
            Toggle(L("每天自动检查更新", "Check for updates daily"), isOn: $automatic)
                .toggleStyle(.switch).controlSize(.small)
            Hint(
                L(
                    "自动检查只提醒。安装前会创建加密恢复点，只替换应用，保留服务器、密码、设置和日志。",
                    "Daily checks only notify you. Installation creates an encrypted recovery point and replaces only the app. Servers, passwords, settings and logs stay in place."
                ))
        }
    }
}
