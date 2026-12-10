import AppKit
import Foundation

@MainActor
final class RestoreModel: ObservableObject {
    enum Stage: String {
        case download = "Скачиваю и проверяю IPA"
        case install = "Устанавливаю на iPhone"
        case verify = "Проверяю установку"
    }

    struct Notice: Identifiable {
        let id = UUID()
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
    @Published private(set) var isManagingAccount = false
    @Published private(set) var accountError: String?
    @Published private(set) var queue: [InstallJob] = []
    @Published private(set) var deviceError: String?
    @Published private(set) var availability: [Int64: CatalogAvailability] = [:]
    @Published private(set) var catalogScan = CatalogScan.idle
    @Published private(set) var checkingGroupID: String?
    @Published var catalogFilter = CatalogFilter.all
    @Published var selectedPhoneID: String? {
        didSet {
            if selectedPhone != nil, notice?.kind == .information { notice = nil }
            startInstallQueue()
        }
    }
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
    private var refreshing = false
    private var installTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var accountRevision = 0

    var selectedPhone: Phone? { phones.first { $0.id == selectedPhoneID } }
    var appID: Int64? { AppTools.storeID(input) }
    var canDownload: Bool { account != nil && appID != nil && stage == nil && !isManagingAccount && !isQueueActive }
    var canInstall: Bool { account != nil && package != nil && selectedPhone != nil && stage == nil && !isManagingAccount && !isQueueActive }
    var isQueueActive: Bool { queue.contains { $0.state.isActive && $0.state != .waitingForPhone } }
    var isScanningCatalog: Bool {
        if case .running = catalogScan { return true }
        return false
    }
    var unconfirmedCatalogCount: Int {
        Catalog.apps.count { availability[$0.id] == .unknown }
    }
    var canCheckAvailability: Bool {
        account != nil && stage == nil && !isManagingAccount && !isQueueActive
            && !isScanningCatalog && checkingGroupID == nil
    }

    func hasAvailabilityResult(for app: CatalogApp) -> Bool {
        switch availability[app.id] {
        case .available, .noLicense, .unavailable: true
        case .checking, .unknown, nil: false
        }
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
            if stage == nil { await refreshConnection(checkAccount: false) }
        }
    }

    func refresh() async {
        await refreshConnection(checkAccount: true, explicit: true)
    }

    private func refreshConnection(checkAccount: Bool, explicit: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if checkAccount && !isManagingAccount && !isQueueActive {
            let revision = accountRevision
            do {
                let updated = try await AppTools.account()
                if revision == accountRevision && !isManagingAccount && !isQueueActive {
                    accountError = nil
                    setAccount(updated)
                }
            } catch {
                if revision == accountRevision && !isManagingAccount {
                    accountError = error.localizedDescription
                    if explicit { notice = Notice(text: error.localizedDescription, kind: .error) }
                }
            }
        }
        do {
            let available = try await AppTools.phones().sorted { $0.id < $1.id }
            if available != phones { phones = available }
            if deviceError != nil { deviceError = nil }
            if !available.contains(where: { $0.id == selectedPhoneID }) {
                selectedPhoneID = available.count == 1 ? available.first?.id : nil
            }
            startInstallQueue()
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
        checkingGroupID = nil
        availability = [:]
        package = nil
        packageAccount = nil
        queue.removeAll()
        account = updated
    }

    func beginSignIn() -> Bool {
        guard stage == nil, !isQueueActive, !isManagingAccount else { return false }
        isManagingAccount = true
        return true
    }

    func finishSignIn(_ email: String) {
        accountError = nil
        setAccount(email)
        notice = Notice(text: "Вход в аккаунт Apple подтверждён.", kind: .success)
    }

    func closeSignIn() {
        isManagingAccount = false
        startInstallQueue()
    }

    func signOut() async {
        guard account != nil, beginSignIn() else { return }
        defer { closeSignIn() }
        do {
            try await AppTools.signOut()
            accountError = nil
            setAccount(nil)
            notice = Notice(text: "Данные входа удалены из Связки ключей.", kind: .success)
        } catch {
            let message = error.localizedDescription
            do { setAccount(try await AppTools.account()) } catch { }
            notice = Notice(text: message, kind: .error)
        }
    }

    func checkCatalog() async {
        if catalogFilter == .available {
            scanCatalog()
            return
        }
        let original = query
        guard let account, !isManagingAccount, !isQueueActive else { return }
        do { try await Task.sleep(for: .milliseconds(350)) }
        catch { return }
        for app in Catalog.results(query: original).prefix(2) {
            guard !Task.isCancelled, canCheckAvailability, query == original, self.account == account else { return }
            await check(app)
        }
    }

    func checkGroup(_ group: CatalogGroup) async {
        guard canCheckAvailability else { return }
        let revision = accountRevision
        checkingGroupID = group.id
        defer {
            if revision == accountRevision { checkingGroupID = nil }
        }

        for app in group.apps.sorted(by: CatalogApp.newestFirst) {
            while revision == accountRevision,
                  stage != nil || isQueueActive || isManagingAccount || availability[app.id] == .checking {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
            guard revision == accountRevision, !Task.isCancelled else { return }
            if !hasAvailabilityResult(for: app) { await check(app, retry: true) }
        }
    }

    func scanCatalog(restart: Bool = false) {
        guard account != nil, scanTask == nil, stage == nil, !isManagingAccount else { return }
        if case .complete = catalogScan, !restart { return }
        let remaining = Catalog.scanOrder.filter { !hasAvailabilityResult(for: $0) }
        guard !remaining.isEmpty else {
            catalogScan = .complete
            return
        }
        let revision = accountRevision
        let alreadyChecked = Catalog.scanOrder.count - remaining.count
        catalogScan = .running(alreadyChecked)
        scanTask = Task {
            defer {
                if revision == accountRevision { scanTask = nil }
            }
            do {
                try await ensureScanAccount()
                for (index, app) in remaining.enumerated() {
                    while stage != nil || isQueueActive || isManagingAccount
                            || checkingGroupID != nil || availability[app.id] == .checking {
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    try Task.checkCancellation()
                    guard revision == accountRevision else { return }
                    if !hasAvailabilityResult(for: app) { await check(app, retry: true) }
                    guard revision == accountRevision, !Task.isCancelled else { return }
                    catalogScan = .running(alreadyChecked + index + 1)
                }
                try await ensureScanAccount()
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
        guard account != nil, !Task.isCancelled, stage == nil, !isManagingAccount, !isQueueActive else { return }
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

    func download() async {
        guard let id = appID, canDownload else { return }
        let app = Catalog.apps.first { $0.id == id }
        stage = .download
        defer {
            stage = nil
            startInstallQueue()
        }
        notice = nil
        let revision = accountRevision
        do {
            try await ensureAccount()
            let downloaded = try await downloadIPA(id: id, app: app, accountRevision: revision)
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
        defer {
            stage = nil
            startInstallQueue()
        }
        notice = nil
        do {
            try await ensureAccount()
            guard packageAccount == account else {
                throw RestoreError("Этот IPA загружен под другим аккаунтом. Скачай его заново.")
            }
            let message = try await installVerified(package, on: phone) { stage = .verify }
            notice = Notice(text: message, kind: .success)
        } catch { notice = Notice(text: error.localizedDescription, kind: .error) }
    }

    func enqueue(_ app: CatalogApp) {
        guard account != nil, stage == nil, !isManagingAccount,
              availability[app.id]?.blocksInstallation != true else { return }
        guard let phone = selectedPhone else {
            let message = phones.isEmpty
                ? "Подключи iPhone по USB и повтори установку."
                : "Выбери iPhone в боковой панели и повтори установку."
            notice = Notice(text: message, kind: .information)
            return
        }
        if let prior = queueItem(for: app) {
            retry(prior)
            return
        }
        let cached = package?.storeID == app.id && packageAccount == account ? package : nil
        queue.append(InstallJob(app: app, phone: phone, package: cached))
        startInstallQueue()
    }

    func queueItem(for app: CatalogApp) -> InstallJob? {
        queue.last {
            $0.app.id == app.id && ($0.phone.id == selectedPhoneID
                                  || (selectedPhoneID == nil && $0.state.isActive))
        }
    }

    func retry(_ job: InstallJob) {
        guard account != nil, stage == nil, !isManagingAccount,
              availability[job.app.id]?.blocksInstallation != true,
              let index = queue.firstIndex(where: { $0.id == job.id }),
              case .failed = queue[index].state else { return }
        queue[index].state = .queued
        startInstallQueue()
    }

    func removeQueued(_ job: InstallJob) {
        queue.removeAll { $0.id == job.id && ($0.state == .queued || $0.state == .waitingForPhone) }
    }

    func clearFinishedJobs() {
        queue.removeAll { !$0.state.isActive }
    }

    private func startInstallQueue() {
        guard account != nil, stage == nil, !isManagingAccount else { return }
        for index in queue.indices where queue[index].state == .waitingForPhone {
            if isPhoneConnected(for: queue[index]) {
                queue[index].state = .queued
            }
        }
        guard installTask == nil, queue.contains(where: { $0.state == .queued }) else { return }
        installTask = Task { await processInstallQueue() }
    }

    private func isPhoneConnected(for job: InstallJob) -> Bool {
        phones.contains { $0.id == job.phone.id }
    }

    private func processInstallQueue() async {
        defer { installTask = nil }
        while let job = queue.first(where: { $0.state == .queued }) {
            do {
                try await ensureAccount()
                guard queue.contains(where: { $0.id == job.id }) else { continue }
                let revision = accountRevision
                let downloaded: IPA
                if let cached = job.package, FileManager.default.fileExists(atPath: cached.url.path) {
                    downloaded = cached
                } else {
                    updateJob(job.id, state: .downloading)
                    downloaded = try await downloadIPA(id: job.app.id, app: job.app, accountRevision: revision)
                }
                guard revision == accountRevision else { return }
                availability[job.app.id] = .available
                guard isPhoneConnected(for: job) else {
                    updateJob(job.id, state: .waitingForPhone, package: downloaded)
                    continue
                }
                updateJob(job.id, state: .installing, package: downloaded)
                _ = try await installVerified(downloaded, on: job.phone)
                updateJob(job.id, state: .installed)
            } catch {
                if queue.contains(where: { $0.id == job.id }) {
                    updateJob(job.id, state: .failed(error.localizedDescription))
                } else {
                    notice = Notice(text: error.localizedDescription, kind: .error)
                }
            }
        }
    }

    private func downloadIPA(id: Int64, app: CatalogApp?, accountRevision revision: Int) async throws -> IPA {
        do {
            return try await AppTools.download(id: id, app: app)
        } catch {
            if revision == accountRevision, let status = (error as? RestoreError)?.availability {
                availability[id] = status
            }
            throw error
        }
    }

    private func updateJob(_ id: UUID, state: InstallJob.State, package: IPA? = nil) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        if let package { queue[index].package = package }
        queue[index].state = state
    }

    private func installVerified(_ package: IPA, on phone: Phone, onVerify: () -> Void = {}) async throws -> String {
        let before = try await AppTools.installed(on: phone)
        if let existing = before.first(where: { $0.bundleID == package.bundleID && $0.isReady }),
           matches(existing, package: package) {
            return "\(package.name) \(package.version) уже установлен на \(phone.title)."
        }
        try await AppTools.install(package, on: phone)
        onVerify()
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
            if let apps = try? await AppTools.installed(on: phone),
               apps.contains(where: { $0.bundleID == package.bundleID && $0.isReady && matches($0, package: package) }) {
                return "\(package.name) \(package.version) установлен на \(phone.title)."
            }
        }
        throw RestoreError("Телефон принял IPA, но установленная версия пока не появилась в списке iOS.")
    }

    func revealPackage() {
        guard let package else { return }
        NSWorkspace.shared.activateFileViewerSelecting([package.url])
    }

    func dismissNotice(_ id: UUID) {
        if notice?.id == id { notice = nil }
    }

    private func ensureAccount() async throws {
        let current = try await AppTools.account()
        guard let current, current == account else {
            setAccount(current)
            throw RestoreError("Аккаунт Apple сменился или вышел из сессии. Повтори действие после входа.")
        }
    }

    private func ensureScanAccount() async throws {
        while stage != nil || isQueueActive || isManagingAccount {
            try await Task.sleep(for: .milliseconds(200))
        }
        let revision = accountRevision
        let current = try await AppTools.account()
        try Task.checkCancellation()
        guard revision == accountRevision, !isManagingAccount else { return }
        guard let current, current == account else {
            setAccount(current)
            throw RestoreError("Аккаунт Apple сменился или вышел из сессии. Повтори проверку после входа.")
        }
    }

    private func matches(_ app: InstalledApp, package: IPA) -> Bool {
        if let appBuild = app.build, let packageBuild = package.build { return appBuild == packageBuild }
        return app.version == package.version
    }
}
