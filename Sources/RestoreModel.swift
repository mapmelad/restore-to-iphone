import AppKit
import Foundation

@MainActor
final class RestoreModel: ObservableObject {
    enum Stage: String {
        case download = "Скачиваю и проверяю IPA"
        case install = "Устанавливаю на iPhone"
        case verify = "Проверяю установку"
    }

    struct Notice {
        let text: String
        let kind: Kind

        enum Kind { case information, success, error }
    }

    enum CatalogScan {
        case idle
        case running(Int)
        case complete
        case failed(String)
    }

    @Published private(set) var account: String?
    @Published private(set) var phones: [Phone] = []
    @Published private(set) var package: IPA?
    @Published private(set) var stage: Stage?
    @Published private(set) var notice: Notice?
    @Published private(set) var waitingForLogin = false
    @Published private(set) var deviceError: String?
    @Published private(set) var availability: [Int64: CatalogAvailability] = [:]
    @Published private(set) var catalogScan = CatalogScan.idle
    @Published var catalogFilter = CatalogFilter.all
    @Published var selectedPhoneID: String?
    @Published var query = ""
    @Published var input = "" {
        didSet {
            if AppTools.storeID(input) != AppTools.storeID(oldValue) {
                package = nil
                notice = nil
            }
        }
    }

    private var packageAccount: String?
    private var previousAccount: String?
    private var refreshing = false
    private var loginDeadline: Date?
    private var scanTask: Task<Void, Never>?
    private var accountRevision = 0

    var selectedPhone: Phone? { phones.first { $0.id == selectedPhoneID } }
    var appID: Int64? { AppTools.storeID(input) }
    var canDownload: Bool { account != nil && appID != nil && stage == nil }
    var canInstall: Bool { account != nil && package != nil && selectedPhone != nil && stage == nil }
    var isScanningCatalog: Bool {
        if case .running = catalogScan { return true }
        return false
    }
    var unconfirmedCatalogCount: Int {
        Catalog.apps.count { availability[$0.id] == .unknown }
    }

    func visibleApps(in group: CatalogGroup) -> [CatalogApp] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = group.matching(term, id: AppTools.storeID(term))
        if catalogFilter == .all { return matches }
        return matches.filter { availability[$0.id] == .available }
    }

    func monitor() async {
        await refreshConnection(checkAccount: true)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            if let loginDeadline, Date() > loginDeadline {
                waitingForLogin = false
                self.loginDeadline = nil
            }
            if stage == nil { await refreshConnection(checkAccount: waitingForLogin) }
        }
    }

    func refresh() async {
        await refreshConnection(checkAccount: true, explicit: true)
    }

    private func refreshConnection(checkAccount: Bool, explicit: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if checkAccount {
            do {
                let updated = try await AppTools.account()
                setAccount(updated)
                if updated != nil && (explicit || updated != previousAccount) {
                    if waitingForLogin { notice = Notice(text: "Вход в Apple Account подтверждён.", kind: .success) }
                    waitingForLogin = false
                    loginDeadline = nil
                }
            } catch {
                if explicit { notice = Notice(text: error.localizedDescription, kind: .error) }
            }
        }
        do {
            let available = try await AppTools.phones().sorted { $0.id < $1.id }
            if available != phones { phones = available }
            if deviceError != nil { deviceError = nil }
            if !available.contains(where: { $0.id == selectedPhoneID }) {
                selectedPhoneID = available.count == 1 ? available.first?.id : nil
            }
        } catch {
            if !phones.isEmpty { phones = [] }
            if selectedPhoneID != nil { selectedPhoneID = nil }
            if deviceError != error.localizedDescription { deviceError = error.localizedDescription }
        }
    }

    private func setAccount(_ updated: String?) {
        guard updated != account else { return }
        accountRevision += 1
        scanTask?.cancel()
        scanTask = nil
        catalogScan = .idle
        availability = [:]
        package = nil
        packageAccount = nil
        account = updated
    }

    func signIn() {
        do {
            try AppTools.openLogin()
            previousAccount = account
            waitingForLogin = true
            loginDeadline = Date().addingTimeInterval(300)
            notice = Notice(text: "Заверши вход в Терминале. Если аккаунт тот же, обнови статус после входа.", kind: .information)
        } catch {
            notice = Notice(text: error.localizedDescription, kind: .error)
        }
    }

    func checkCatalog() async {
        if catalogFilter == .available {
            scanCatalog()
            return
        }
        let original = query
        guard let account else { return }
        do { try await Task.sleep(for: .milliseconds(350)) }
        catch { return }
        for app in Catalog.results(query: original).prefix(2) {
            guard !Task.isCancelled, !isScanningCatalog, query == original, self.account == account else { return }
            await check(app)
        }
    }

    func scanCatalog(restart: Bool = false) {
        guard account != nil, scanTask == nil, stage == nil else { return }
        if case .complete = catalogScan, !restart { return }
        let revision = accountRevision
        catalogScan = .running(0)
        scanTask = Task {
            defer {
                if revision == accountRevision { scanTask = nil }
            }
            do {
                try await ensureAccount()
                for (index, app) in Catalog.scanOrder.enumerated() {
                    while stage != nil || availability[app.id] == .checking {
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    try Task.checkCancellation()
                    guard revision == accountRevision else { return }
                    await check(app, retry: true)
                    guard revision == accountRevision, !Task.isCancelled else { return }
                    catalogScan = .running(index + 1)
                }
                try await ensureAccount()
                guard revision == accountRevision, !Task.isCancelled else { return }
                catalogScan = .complete
            } catch {
                if revision == accountRevision {
                    catalogScan = .failed(error.localizedDescription)
                }
            }
        }
    }

    func check(_ app: CatalogApp, retry: Bool = false) async {
        guard account != nil, !Task.isCancelled, stage == nil else { return }
        let previous = availability[app.id]
        guard previous != .checking, previous == nil || retry else { return }
        let revision = accountRevision
        availability[app.id] = .checking
        do {
            let status = try await AppTools.availability(for: app)
            guard revision == accountRevision, availability[app.id] == .checking else { return }
            availability[app.id] = status
        } catch is CancellationError {
            if revision == accountRevision, availability[app.id] == .checking {
                availability[app.id] = previous
            }
        } catch {
            if revision == accountRevision, availability[app.id] == .checking {
                availability[app.id] = .unknown
            }
        }
    }

    func download(_ selectedApp: CatalogApp? = nil) async {
        if let selectedApp {
            guard account != nil, stage == nil else { return }
            input = String(selectedApp.id)
        }
        guard let id = appID, canDownload else { return }
        let app = selectedApp ?? Catalog.apps.first { $0.id == id }
        stage = .download
        defer { stage = nil }
        notice = nil
        do {
            try await ensureAccount()
            let revision = accountRevision
            let downloaded = try await AppTools.download(id: id, app: app)
            guard revision == accountRevision else { return }
            package = downloaded
            availability[id] = .available
            packageAccount = account
            notice = Notice(text: "IPA получен от Apple и готов к установке.", kind: .success)
        } catch { notice = Notice(text: error.localizedDescription, kind: .error) }
    }

    func install() async {
        guard let package, let phone = selectedPhone, canInstall else { return }
        stage = .install
        defer { stage = nil }
        notice = nil
        do {
            try await ensureAccount()
            guard packageAccount == account else {
                throw RestoreError("Этот IPA загружен под другим аккаунтом. Скачай его заново.")
            }
            let before = try await AppTools.installed(on: phone)
            if let existing = before.first(where: { $0.bundleID == package.bundleID && $0.isReady }),
               matches(existing, package: package) {
                notice = Notice(text: "\(package.name) \(package.version) уже установлен на \(phone.title).", kind: .success)
                return
            }
            try await AppTools.install(package, on: phone)
            stage = .verify
            for attempt in 0..<4 {
                if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                if let apps = try? await AppTools.installed(on: phone),
                   apps.contains(where: { $0.bundleID == package.bundleID && $0.isReady && matches($0, package: package) }) {
                    notice = Notice(text: "\(package.name) \(package.version) установлен на \(phone.title).", kind: .success)
                    return
                }
            }
            throw RestoreError("Телефон принял IPA, но установленная версия пока не появилась в списке iOS.")
        } catch { notice = Notice(text: error.localizedDescription, kind: .error) }
    }

    func revealPackage() {
        guard let package else { return }
        NSWorkspace.shared.activateFileViewerSelecting([package.url])
    }

    private func ensureAccount() async throws {
        let current = try await AppTools.account()
        guard let current, current == account else {
            setAccount(current)
            throw RestoreError("Аккаунт Apple сменился или вышел из сессии. Повтори действие после входа.")
        }
    }

    private func matches(_ app: InstalledApp, package: IPA) -> Bool {
        if let appBuild = app.build, let packageBuild = package.build { return appBuild == packageBuild }
        return app.version == package.version
    }
}
