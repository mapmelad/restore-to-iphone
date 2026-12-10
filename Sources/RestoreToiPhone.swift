import AppKit
import SwiftUI

@main
struct RestoreToiPhone: App {
    @StateObject private var model = RestoreModel()

    var body: some Scene {
        WindowGroup("Вернуть на iPhone") {
            RestoreView(model: model)
                .frame(minWidth: 850, minHeight: 610)
                .task { await model.monitor() }
        }
        .defaultSize(width: 980, height: 680)
        .windowToolbarStyle(.unifiedCompact)
    }
}

private struct RestoreView: View {
    enum Source: String, CaseIterable {
        case catalog = "Каталог"
        case address = "Ссылка или ID"

        var icon: String { self == .catalog ? "square.grid.2x2" : "link" }
    }

    @ObservedObject var model: RestoreModel
    @State private var source = Source.catalog
    @State private var expandedGroups: [String: Bool] = [:]
    @State private var categoryFilter: CatalogCategory?
    @State private var showsLogin = false
    @State private var showsQueue = false
    @State private var confirmsSignOut = false
    @State private var hiddenPackageURL: URL?
    @FocusState private var addressFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sourceSelection

    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.43, green: 0.85, blue: 0.75)
                             : Color(red: 0.02, green: 0.41, blue: 0.35)
    }
    private var isBusy: Bool { model.stage != nil || model.isManagingAccount }
    private var cardFill: Color {
        colorScheme == .dark ? .white.opacity(0.048) : .white.opacity(0.72)
    }
    private var separator: Color {
        colorScheme == .dark ? .white.opacity(0.1) : .black.opacity(0.085)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 222)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                header
                HStack {
                    sourceSwitcher
                    Spacer(minLength: 4)
                    if !model.queue.isEmpty { installQueueButton }
                }
                sourcePanel
                if let package = model.package, package.url != hiddenPackageURL {
                    packagePanel(package)
                }
                if let stage = model.stage {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(stage.rawValue).font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack(alignment: .topTrailing) {
                    Color(nsColor: .windowBackgroundColor)
                    RadialGradient(colors: [accent.opacity(colorScheme == .dark ? 0.14 : 0.09), .clear],
                                   center: .topTrailing, startRadius: 2, endRadius: 455)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let notice = model.notice {
                    noticeBanner(notice)
                        .padding(.trailing, 24)
                        .padding(.bottom, 20)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.notice?.id)
        }
        .tint(accent)
        .sheet(isPresented: $showsLogin, onDismiss: model.closeSignIn) {
            AppleLoginSheet(email: model.account, authenticated: model.finishSignIn)
        }
        .confirmationDialog("Выйти из аккаунта Apple?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) { Task { await model.signOut() } }
        } message: {
            Text("Удалим сохранённые данные входа ipatool из Связки ключей этого Mac. Скачанные IPA останутся в папке приложения.")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.app")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text("Восстановление")
                    .font(.system(size: 14, weight: .semibold))
            }
            .padding(.bottom, 8)

            accountCard
            deviceCard
            Spacer(minLength: 0)
        }
        .padding(16)
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            Rectangle().fill(.regularMaterial)
            accent.opacity(colorScheme == .dark ? 0.045 : 0.025)
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                sidebarTitle("Аккаунт Apple", icon: "person.crop.circle")
                Spacer(minLength: 4)
                if model.account != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(accent)
                        .accessibilityLabel("Вход выполнен")
                }
            }
            if let account = model.account {
                Text(account)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(account)
            } else {
                Text("Вход не выполнен")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if let error = model.accountError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(model.account == nil ? "Войти…" : "Сменить…") {
                    if model.beginSignIn() { showsLogin = true }
                }
                .help("Войти в аккаунт Apple")
                if model.account != nil {
                    Button("Выйти…") { confirmsSignOut = true }
                }
            }
            .controlSize(.small)
            .disabled(isBusy || model.isQueueActive)
        }
        .padding(12)
        .modifier(Surface(fill: cardFill, border: separator, radius: 13))
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                sidebarTitle("iPhone по USB", icon: "cable.connector")
                Spacer(minLength: 4)
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Обновить список iPhone и состояние входа")
                .accessibilityLabel("Обновить подключение")
                .disabled(isBusy)
            }
            if model.phones.isEmpty {
                Text(model.deviceError ?? "Подключи разблокированный iPhone. Разреши аксессуар на Mac, если появится запрос, и нажми «Доверять» на iPhone.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("iPhone для установки", selection: $model.selectedPhoneID) {
                    Text("Выбери iPhone").tag(String?.none)
                    ForEach(model.phones) { phone in
                        let hasSameName = model.phones.contains { $0.id != phone.id && $0.title == phone.title }
                        Text(hasSameName ? "\(phone.title) · \(phone.id.suffix(4))" : phone.title)
                            .tag(Optional(phone.id))
                    }
                }
                .labelsHidden()
                .tint(nil)
                .disabled(isBusy)
                if let phone = model.selectedPhone {
                    Label {
                        Text(phone.subtitle)
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 6))
                            .foregroundStyle(accent)
                    }
                    .font(.system(size: 11))
                }
            }
        }
        .padding(12)
        .modifier(Surface(fill: cardFill, border: separator, radius: 13))
    }

    private func sidebarTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private var sourceSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(Source.allCases, id: \.self) { item in
                Button {
                    if reduceMotion {
                        source = item
                    } else {
                        withAnimation(.smooth(duration: 0.26)) { source = item }
                    }
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(source == item ? accent : .secondary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background {
                            if source == item {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(accent.opacity(0.13))
                                    .matchedGeometryEffect(id: "source", in: sourceSelection)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(source == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(separator).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Источник приложения")
        .disabled(isBusy)
    }

    private var installQueueButton: some View {
        let waiting = model.queue.contains { $0.state == .waitingForPhone }
        let failed = model.queue.count {
            if case .failed = $0.state { return true }
            return false
        }
        return Button {
            showsQueue.toggle()
        } label: {
            HStack(spacing: 7) {
                if model.isQueueActive {
                    ProgressView().controlSize(.small)
                } else if waiting {
                    Image(systemName: "hourglass")
                } else {
                    Image(systemName: failed == 0 ? "checkmark.circle" : "exclamationmark.circle")
                }
                Text("Установки")
                Text("\(model.queue.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(.large)
        .popover(isPresented: $showsQueue, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Очередь установки").font(.headline)
                    Spacer()
                    if model.queue.contains(where: { !$0.state.isActive }) {
                        Button("Очистить завершённые") {
                            model.clearFinishedJobs()
                            if model.queue.isEmpty { showsQueue = false }
                        }
                        .buttonStyle(.link)
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.queue) { job in installJobRow(job) }
                    }
                    .padding(.trailing, 6)
                }
                .frame(idealHeight: min(320, CGFloat(max(1, model.queue.count)) * 65), maxHeight: 320)
            }
            .padding(16)
            .frame(width: 415)
        }
    }

    private func installJobRow(_ job: InstallJob) -> some View {
        HStack(alignment: .top, spacing: 11) {
            CatalogArtwork(app: job.app, size: 31)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.package?.name ?? job.app.name).fontWeight(.semibold)
                Text("\(job.phone.title) · \(job.state.label)")
                    .foregroundStyle(.secondary)
                if case .failed(let reason) = job.state {
                    Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 12))
            Spacer(minLength: 4)
            switch job.state {
            case .queued, .waitingForPhone:
                Button("Убрать") { model.removeQueued(job) }
                    .help("Убрать заявку из очереди")
            case .failed:
                if model.availability[job.app.id]?.blocksInstallation != true {
                    Button("Повторить") { model.retry(job) }.disabled(isBusy)
                }
            case .downloading, .installing:
                ProgressView().controlSize(.small)
            case .installed:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Вернуть на iPhone")
                .font(.system(size: 36, weight: .bold))
                .tracking(-1.25)
                .accessibilityAddTraits(.isHeader)
            Text("Найди удалённое приложение и установи оригинальный IPA по USB.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourcePanel: some View {
        VStack(alignment: .leading, spacing: 17) {
            if source == .address {
                addressInput
            } else {
                catalogPanel
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: source == .catalog ? .infinity : nil, alignment: .topLeading)
        .modifier(Surface(fill: cardFill, border: separator, radius: 17))
    }

    private var addressInput: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("App Store ID или ссылка")
                .font(.system(size: 13, weight: .semibold))
            HStack(spacing: 9) {
                TextField("https://apps.apple.com/…/id417281773", text: $model.input)
                    .textFieldStyle(.plain)
                    .focused($addressFocused)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .modifier(Surface(fill: .primary.opacity(0.04),
                                      border: addressFocused ? accent.opacity(0.75) : separator, radius: 9))
                    .accessibilityLabel("App Store ID или ссылка")
                Button {
                    if let value = NSPasteboard.general.string(forType: .string) { model.input = value }
                } label: {
                    Image(systemName: "clipboard")
                }
                .controlSize(.large)
                .help("Вставить ссылку или ID")
                .accessibilityLabel("Вставить из буфера обмена")
            }
            .disabled(isBusy)
            if !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.appID == nil {
                Text("Введи числовой ID или ссылку apps.apple.com.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Text("Доступная сборка подбирается автоматически.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            HStack {
                Button("Скачать IPA", systemImage: "arrow.down") { Task { await model.download() } }
                    .buttonStyle(PrimaryActionStyle(accent: accent))
                    .disabled(!model.canDownload)
                if let id = model.appID, model.account != nil, model.availability[id]?.blocksInstallation != true {
                    let app = Catalog.apps.first { $0.id == id } ?? CatalogApp(id: id, name: "App Store ID \(id)")
                    Button("Скачать и установить", systemImage: "iphone") { model.enqueue(app) }
                        .help(model.selectedPhone.map { "Добавить установку на \($0.title) в очередь" }
                              ?? "Для установки выбери iPhone в боковой панели")
                        .disabled(isBusy || model.queueItem(for: app)?.state.isActive == true
                                  || model.queueItem(for: app)?.state == .installed)
                }
                if model.account == nil {
                    Text("Сначала войди в аккаунт слева.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var catalogPanel: some View {
        let groups = Catalog.groups.compactMap { group -> (group: CatalogGroup, apps: [CatalogApp])? in
            guard categoryFilter == nil || group.category == categoryFilter else { return nil }
            let apps = model.visibleApps(in: group)
            return apps.isEmpty ? nil : (group, apps)
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                catalogSearch
                Picker("Категория каталога", selection: $categoryFilter) {
                    Text("Все категории").tag(nil as CatalogCategory?)
                    ForEach(CatalogCategory.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                .labelsHidden()
                .frame(width: 132)
                .disabled(isBusy)
                Picker("Фильтр каталога", selection: $model.catalogFilter) {
                    ForEach(CatalogFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 149)
                .disabled(isBusy)
            }
            if model.catalogFilter == .available {
                catalogScanStatus
            }
            if groups.isEmpty {
                Text(catalogEmptyMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(CatalogCategory.allCases, id: \.self) { category in
                            let section = groups.filter { $0.group.category == category }
                            if let first = section.first {
                                Text(category.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 8)
                                    .padding(.bottom, 4)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(section, id: \.group.id) { result in
                                    if result.group.id != first.group.id {
                                        Divider().padding(.leading, 60)
                                    }
                                    if result.group.isGroup {
                                        catalogGroup(result.group, showing: result.apps)
                                    } else if let app = result.apps.first {
                                        catalogRow(app, title: result.group.title)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(minHeight: 108, maxHeight: .infinity)
                .id(categoryFilter)
            }
            if model.account == nil, model.catalogFilter == .all {
                Text("Войди, чтобы проверить доступность для своего аккаунта.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.query) { expandedGroups.removeAll() }
        .onChange(of: categoryFilter) { expandedGroups.removeAll() }
        .onChange(of: model.catalogFilter) { expandedGroups.removeAll() }
        .task(id: [model.account ?? "", model.catalogFilter.rawValue,
                   model.catalogFilter == .all ? model.query : "", String(model.isManagingAccount)]) {
            await model.checkCatalog()
        }
    }

    private var catalogSearch: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Поиск по названию приложения", text: $model.query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Поиск приложений")
                .disabled(isBusy)
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Очистить поиск")
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var catalogScanStatus: some View {
        if model.account != nil {
            HStack(spacing: 9) {
                switch model.catalogScan {
                case .idle: EmptyView()
                case .running(let count):
                    ProgressView(value: Double(count), total: Double(Catalog.apps.count))
                        .frame(maxWidth: 75)
                        .accessibilityHidden(true)
                    Text("Проверено \(count) из \(Catalog.apps.count)")
                case .complete:
                    if model.unconfirmedCatalogCount > 0 {
                        Text("Не удалось проверить \(model.unconfirmedCatalogCount) из \(Catalog.apps.count)")
                    } else {
                        Text("Проверены все выпуски")
                    }
                case .failed(let reason):
                    Text(reason)
                }
                Spacer(minLength: 4)
                if !model.isScanningCatalog, Catalog.apps.contains(where: { !model.hasAvailabilityResult(for: $0) }) {
                    Button("Проверить оставшиеся", systemImage: "arrow.clockwise") {
                        model.scanCatalog(restart: true)
                    }
                    .controlSize(.small)
                    .disabled(isBusy)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    private var catalogEmptyMessage: String {
        if model.catalogFilter == .all {
            if let categoryFilter { return "В категории «\(categoryFilter.title)» ничего не найдено." }
            return "Приложения нет в каталоге. Исходную ссылку App Store можно открыть во вкладке «Ссылка или ID»."
        }
        if model.account == nil { return "Войди, чтобы проверить доступность для своего аккаунта." }
        if model.isScanningCatalog { return "Подтверждённые выпуски появятся по мере проверки." }
        if categoryFilter != nil || !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Здесь пока нет подтверждённых выпусков."
        }
        return "Apple пока не подтвердила доступ ни к одному выпуску."
    }

    private func catalogGroup(_ group: CatalogGroup, showing apps: [CatalogApp]) -> some View {
        let expanded = expandedGroups[group.id] ?? (model.catalogFilter == .available || !model.query.isEmpty)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    expandedGroups[group.id] = !expanded
                } label: {
                    HStack(spacing: 12) {
                        CatalogArtwork(app: group.apps[0], size: 44, artworkID: group.artworkID)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.title).font(.system(size: 15, weight: .semibold))
                            Text(apps.count == group.apps.count
                                 ? "Выпусков \(apps.count)" : "\(apps.count) из \(group.apps.count) выпусков")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Развёрнуто" : "Свёрнуто")
                if model.catalogFilter == .all {
                    groupAvailability(group)
                        .padding(.leading, 6)
                }
            }
            .padding(.vertical, 9)
            .padding(.leading, 4)
            .padding(.trailing, 12)
            if expanded {
                VStack(spacing: 0) {
                    ForEach(apps.sorted(by: CatalogApp.newestFirst)) { app in
                        catalogRow(app, nested: true)
                    }
                }
                .padding(.leading, 20)
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private func groupAvailability(_ group: CatalogGroup) -> some View {
        if model.checkingGroupID == group.id {
            availabilityLabel(.checking)
        } else if group.apps.allSatisfy({ model.hasAvailabilityResult(for: $0) }) {
            let availableCount = group.apps.count { model.availability[$0.id] == .available }
            Text("Доступно \(availableCount) из \(group.apps.count)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else {
            Button("Проверить все", systemImage: "checkmark.shield") {
                expandedGroups[group.id] = true
                Task { await model.checkGroup(group) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Проверить доступность всех выпусков группы")
            .accessibilityLabel("Проверить все выпуски \(group.title)")
            .disabled(!model.canCheckAvailability)
        }
    }

    private func catalogRow(_ app: CatalogApp, title: String? = nil, nested: Bool = false) -> some View {
        let availability = model.availability[app.id]
        let job = model.queueItem(for: app)
        let phone = model.selectedPhone
        return HStack(spacing: 12) {
            CatalogArtwork(app: app, size: nested ? 36 : 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title ?? app.name)
                    .font(.system(size: nested ? 13 : 15, weight: .semibold))
                if let name = app.homeScreenName ?? (title != nil && title != app.name ? app.name : nil) {
                    Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let release = app.release {
                    Label(release.label, systemImage: "calendar")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help("Дата выхода в App Store · \(release.source.host() ?? release.source.absoluteString)")
                        .accessibilityLabel("Вышло \(release.label)")
                }
                if let job, availability?.blocksInstallation != true {
                    Text(job.state.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(job.state == .installed ? Color.green : .secondary)
                } else if let package = model.package, package.storeID == app.id {
                    Text("Версия \(package.version)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            catalogAvailability(app, status: availability, allowsCheck: !nested)
            if availability?.blocksInstallation != true, job?.state != .installed {
                Button("Установить", systemImage: "iphone") { model.enqueue(app) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(phone.map { "Скачать IPA и установить на \($0.title)" } ?? "Для установки выбери iPhone в боковой панели")
                    .accessibilityLabel("Установить \(app.name)")
                    .disabled(model.account == nil || isBusy || job?.state.isActive == true)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, nested ? 6 : 9)
    }

    private func catalogAvailability(_ app: CatalogApp, status: CatalogAvailability?, allowsCheck: Bool) -> some View {
        HStack(spacing: 5) {
            if let status {
                availabilityLabel(status)
            } else if !allowsCheck {
                Text("Не проверено").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if allowsCheck, status == nil || status == .unknown {
                Button {
                    Task { await model.check(app, retry: true) }
                } label: {
                    if status == .unknown {
                        Image(systemName: "arrow.clockwise")
                    } else {
                        Label("Проверить", systemImage: "checkmark.shield")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(model.account == nil ? "Войди в аккаунт Apple, чтобы проверить выпуск" : "Проверить, выдаёт ли Apple этот выпуск твоему аккаунту")
                .accessibilityLabel(status == .unknown ? "Повторить проверку \(app.name)" : "Проверить доступность \(app.name)")
                .disabled(!model.canCheckAvailability)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 94, alignment: .trailing)
    }

    @ViewBuilder private func availabilityLabel(_ availability: CatalogAvailability) -> some View {
        switch availability {
        case .available: Label("Доступно", systemImage: "checkmark.circle.fill")
            .foregroundStyle(colorScheme == .dark ? Color.green : Color(red: 0.09, green: 0.44, blue: 0.24))
            .font(.system(size: 11, weight: .medium))
            .help("Apple подтвердила доступ к сборке для этого аккаунта")
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                Text("Проверяю…")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        case .noLicense:
            Text("Нет в покупках")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("Apple не подтвердила покупку или прошлую загрузку этого выпуска для текущего аккаунта")
        case .unavailable: Text("Недоступно").font(.system(size: 11)).foregroundStyle(.secondary)
        case .unknown: Text("Не удалось проверить").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func packagePanel(_ package: IPA) -> some View {
        HStack(spacing: 15) {
            if let app = Catalog.apps.first(where: { $0.id == package.storeID }) {
                CatalogArtwork(app: app, size: 50)
            } else {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 50, height: 50)
                    .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(package.name).font(.system(size: 17, weight: .semibold))
                Text("Версия \(package.version)  ·  \(package.size)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("Показать IPA в Finder") { model.revealPackage() }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
            Spacer()
            Button("Установить на iPhone", systemImage: "arrow.down.to.line") {
                Task { await model.install() }
            }
            .buttonStyle(PrimaryActionStyle(accent: accent))
            .disabled(!model.canInstall)
            dismissButton("Скрыть карточку IPA") { hiddenPackageURL = package.url }
        }
        .padding(17)
        .modifier(Surface(fill: cardFill, border: separator, radius: 14))
    }

    private func noticeBanner(_ notice: RestoreModel.Notice) -> some View {
        let icon = switch notice.kind {
        case .information: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.circle.fill"
        }
        let color = switch notice.kind {
        case .information: accent
        case .success: Color.green
        case .error: Color.orange
        }
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(notice.text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            dismissButton("Закрыть уведомление") { model.dismissNotice(notice.id) }
        }
        .padding(12)
        .frame(maxWidth: 378)
        .background(color.opacity(0.10), in: shape)
        .background(.regularMaterial, in: shape)
        .overlay { shape.strokeBorder(separator).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .task(id: notice.id) {
            guard notice.kind == .success else { return }
            do { try await Task.sleep(for: .seconds(6)) }
            catch { return }
            model.dismissNotice(notice.id)
        }
    }

    private func dismissButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct Surface: ViewModifier {
    let fill: Color
    let border: Color
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(border).allowsHitTesting(false) }
    }
}

private struct PrimaryActionStyle: ButtonStyle {
    let accent: Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? Color.black.opacity(0.87) : .white)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(accent.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 10))
            .opacity(isEnabled ? 1 : 0.42)
    }
}
