import AppKit
import Foundation

struct StoreVersions: Decodable {
    let externalVersionIdentifiers: [String]
}

struct Phone: Decodable, Identifiable, Hashable {
    let id: String
    let product: String
    let version: String
    let connection: String

    enum CodingKeys: String, CodingKey {
        case id = "Udid", product = "ProductType", version = "ProductVersion"
        case connection = "ConnectionType"
    }

    var title: String {
        switch product {
        case "iPhone15,2": "iPhone 14 Pro"
        case "iPhone15,3": "iPhone 14 Pro Max"
        case "iPhone16,1": "iPhone 15 Pro"
        case "iPhone16,2": "iPhone 15 Pro Max"
        case "iPhone17,1": "iPhone 16 Pro"
        case "iPhone17,2": "iPhone 16 Pro Max"
        case "iPhone18,1": "iPhone 17 Pro"
        case "iPhone18,2": "iPhone 17 Pro Max"
        case "iPhone18,3": "iPhone 17"
        case "iPhone19,2": "iPhone 18 Pro"
        default: "iPhone (\(product))"
        }
    }

    var subtitle: String { "iOS \(version)  ·  …\(id.suffix(4))" }
}

struct StoreAccount: Decodable {
    let email: String?
}

struct IPA {
    let url: URL
    let storeID: Int64
    let bundleID: String
    let name: String
    let version: String
    let build: String?
    let size: String
}

struct InstalledApp: Decodable {
    let bundleID: String
    let version: String?
    let build: String?
    let path: String?
    let demoted: Bool?
    let placeholder: Bool?

    enum CodingKeys: String, CodingKey {
        case bundleID = "CFBundleIdentifier", version = "CFBundleShortVersionString"
        case build = "CFBundleVersion", path = "Path"
        case demoted = "IsDemotedApp", placeholder = "IsPlaceholder"
    }

    var isReady: Bool { path?.isEmpty == false && demoted != true && placeholder != true }
}

struct RestoreError: LocalizedError {
    let errorDescription: String?
    let availability: CatalogAvailability?

    init(_ message: String, availability: CatalogAvailability? = nil) {
        errorDescription = message
        self.availability = availability
    }
}

enum AppTools {
    private struct PhoneList: Decodable { let deviceList: [Phone] }
    private struct VersionMetadata: Decodable { let externalVersionID: String; let displayVersion: String }
    private struct CommandResult { let data: Data; let status: Int32 }
    private enum StoreFailure: Equatable { case account, license, unavailable, rateLimit, other }
    private static let storeOptions = ["--format", "json", "--non-interactive"]
    private static let storeQueue = DispatchQueue(label: "local.restoretoiphone.store", qos: .userInitiated)

    static func storeID(_ input: String) -> Int64? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if digitsOnly(value), let id = Int64(value), id > 0 { return id }
        guard let link = URLComponents(string: value),
              ["https", "http", "itms-apps"].contains(link.scheme?.lowercased() ?? ""),
              ["apps.apple.com", "itunes.apple.com"].contains(link.host?.lowercased() ?? ""),
              let part = link.path.split(separator: "/").last,
              part.hasPrefix("id"), digitsOnly(String(part.dropFirst(2))),
              let id = Int64(part.dropFirst(2)), id > 0 else { return nil }
        return id
    }

    static func account() async throws -> String? {
        let result = try await store(["auth", "info"], timeout: 15)
        if result.status != 0 {
            let diagnostic = String(decoding: result.data, as: UTF8.self).lowercased()
            if ["user interaction is not allowed", "authorization denied", "permission denied",
                "keychain passphrase is required", "user canceled"].contains(where: diagnostic.contains) {
                throw RestoreError("ipatool не получил доступ к Связке ключей. Разблокируй её и подтверди системный запрос.")
            }
        }
        return decode(StoreAccount.self, from: result.data)?.email.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func phones() async throws -> [Phone] {
        let result = try await run(tool("ios"), ["list", "--details"], timeout: 15)
        guard result.status == 0, let list = decode(PhoneList.self, from: result.data) else {
            throw RestoreError("Не удалось прочитать список iPhone. Проверь подключение по USB.")
        }
        var seen = Set<String>()
        return list.deviceList.filter { $0.connection == "USB" && $0.product.hasPrefix("iPhone") && seen.insert($0.id).inserted }
    }

    static func availability(for app: CatalogApp) async throws -> CatalogAvailability {
        let result = try await store(["list-versions", "--platform", "iphone", "--app-id", String(app.id)], timeout: 24)
        if result.status == 0, let versions = decode(StoreVersions.self, from: result.data),
           !versions.externalVersionIdentifiers.isEmpty {
            return .available
        }
        switch storeFailure(result) {
        case .license: return .noLicense
        case .account, .rateLimit: return .unknown
        case .unavailable, .other:
            if let build = app.recoveryVersionID {
                let pinned = try await store(["get-version-metadata", "--platform", "iphone",
                                              "--app-id", String(app.id), "--external-version-id", build], timeout: 25)
                if pinned.status == 0, let metadata = decode(VersionMetadata.self, from: pinned.data),
                   metadata.externalVersionID == build, !metadata.displayVersion.isEmpty {
                    return .available
                }
                switch storeFailure(pinned) {
                case .license: return .noLicense
                case .unavailable: return .unavailable
                default: return .unknown
                }
            }
            return storeFailure(result) == .unavailable ? .unavailable : .unknown
        }
    }

    static func download(id: Int64, app: CatalogApp?) async throws -> IPA {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        let destination = support.appendingPathComponent("RestoreToiPhone/Downloads/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = destination.appendingPathComponent("App-\(id).ipa")
        var ready = false
        defer { if !ready { try? FileManager.default.removeItem(at: destination) } }
        let arguments = ["download", "--platform", "iphone", "--app-id", String(id), "--output", file.path]
        var requestedVersion = ""
        var result = try await store(arguments, timeout: 300)
        if result.status != 0, let recoveryVersion = app?.recoveryVersionID,
           [.unavailable, .other].contains(storeFailure(result)) {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            requestedVersion = recoveryVersion
            result = try await store(arguments + ["--external-version-id", recoveryVersion], timeout: 300)
        }
        guard result.status == 0, FileManager.default.fileExists(atPath: file.path) else {
            throw storeError(result, fallback: "Apple не выдала IPA для этого приложения.")
        }
        let package = try await inspect(file, id: id, versionID: requestedVersion, app: app)
        ready = true
        return package
    }

    static func installed(on phone: Phone) async throws -> [InstalledApp] {
        let result = try await run(tool("ios"), ["apps", "--udid=\(phone.id)"], timeout: 25)
        guard result.status == 0, let apps = decode([InstalledApp].self, from: result.data) else {
            throw RestoreError("Не удалось прочитать приложения. Разблокируй iPhone и подтверди доверие к Mac.")
        }
        return apps
    }

    static func install(_ package: IPA, on phone: Phone) async throws {
        guard try await phones().contains(where: { $0.id == phone.id }) else {
            throw RestoreError("Выбранный iPhone отсоединился. Подключи его и повтори установку.")
        }
        let result = try await run(tool("ios"), ["install", "--udid=\(phone.id)", "--path=\(package.url.path)"], timeout: 300)
        guard result.status == 0 else {
            throw RestoreError("iOS отклонила установку. Разблокируй iPhone и проверь, что в «Контент и покупки» выбран тот же аккаунт Apple.")
        }
    }

    static func loginExecutable() throws -> URL {
        try tool("ipatool")
    }

    static func signOut() async throws {
        let result = try await store(["auth", "revoke"], timeout: 20)
        guard result.status == 0 else {
            throw RestoreError("Не удалось удалить данные входа. Проверь доступ ipatool к Связке ключей macOS.")
        }
    }

    static func digitsOnly(_ input: String) -> Bool {
        !input.isEmpty && input.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func inspect(_ url: URL, id: Int64, versionID: String = "", app: CatalogApp? = nil) async throws -> IPA {
        let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
        let manifest = try await run(unzip, ["-Z1", url.path], timeout: 20, binaryOutput: true)
        let entries = String(decoding: manifest.data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        guard manifest.status == 0,
              !entries.contains(where: { $0.hasPrefix("/") || $0.split(separator: "/").contains("..") }),
              let infoPath = entries.filter({ $0.hasPrefix("Payload/") && $0.split(separator: "/").count == 3
                                            && $0.hasSuffix(".app/Info.plist") }).only,
              !infoPath.contains(where: { "*?[]".contains($0) }) else {
            throw RestoreError("Скачанный файл не похож на корректный IPA приложения для iPhone.")
        }
        let parent = String(infoPath.dropLast("Info.plist".count))
        guard entries.contains(where: { $0.hasPrefix(parent + "SC_Info/") && $0.hasSuffix(".sinf") }) else {
            throw RestoreError("В IPA отсутствуют данные лицензии App Store. Установка остановлена.")
        }
        let info = try await readPlist(infoPath, in: url)
        let metadata = try await readPlist("iTunesMetadata.plist", in: url)
        let metadataID = (metadata["itemId"] as? NSNumber)?.int64Value ?? (metadata["itemId"] as? String).flatMap(Int64.init)
        let metadataVersion = (metadata["softwareVersionExternalIdentifier"] as? NSNumber)?.stringValue
            ?? metadata["softwareVersionExternalIdentifier"] as? String
        guard metadataID == id,
              let bundleID = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              app?.bundleID == nil || app?.bundleID == bundleID else {
            throw RestoreError("ID скачанного IPA не совпадает с запрошенным приложением.")
        }
        if !versionID.isEmpty && metadataVersion != versionID {
            throw RestoreError("Внутренний ID скачанной сборки не совпадает с запрошенным.")
        }
        let integrity = try await run(unzip, ["-tqq", url.path], timeout: 100, binaryOutput: true)
        guard integrity.status == 0 else { throw RestoreError("Архив IPA повреждён. Попробуй скачать его заново.") }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let name = (info["CFBundleDisplayName"] as? String) ?? app?.name
            ?? (metadata["itemName"] as? String) ?? (info["CFBundleName"] as? String) ?? bundleID
        return IPA(url: url, storeID: id, bundleID: bundleID, name: name, version: version,
                   build: info["CFBundleVersion"] as? String,
                   size: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
    }

    private static func readPlist(_ entry: String, in file: URL) async throws -> [String: Any] {
        let result = try await run(URL(fileURLWithPath: "/usr/bin/unzip"),
                                   ["-p", file.path, entry], timeout: 15, binaryOutput: true)
        guard result.status == 0,
              let plist = try PropertyListSerialization.propertyList(from: result.data, options: [], format: nil)
                as? [String: Any] else { throw RestoreError("Не удалось проверить метаданные IPA.") }
        return plist
    }

    private static func store(_ arguments: [String], timeout: TimeInterval = 45) async throws -> CommandResult {
        try Task.checkCancellation()
        return try await run(tool("ipatool"), arguments + storeOptions, timeout: timeout, queue: storeQueue)
    }

    private static func storeFailure(_ result: CommandResult) -> StoreFailure {
        let text = String(decoding: result.data, as: UTF8.self).lowercased()
        if ["not provisioned", "password token", "not logged in", "sign in required", "auth login"].contains(where: text.contains) {
            return .account
        }
        if ["license required", "license not found", "not purchased", "purchase is required", "license is required"].contains(where: text.contains) {
            return .license
        }
        if ["item not available", "app not found", "not available in", "version is unavailable",
            "item is not available", "version not found", "item not found"].contains(where: text.contains) {
            return .unavailable
        }
        if ["rate limit", "too many requests", "429"].contains(where: text.contains) {
            return .rateLimit
        }
        return .other
    }

    private static func storeError(_ result: CommandResult, fallback: String) -> RestoreError {
        switch storeFailure(result) {
        case .account: RestoreError("Сессия Apple устарела. Открой вход в аккаунт Apple, затем повтори запрос.")
        case .license:
            RestoreError("Apple не нашла покупку для этого аккаунта. Проверь, с какого аккаунта ты скачивал приложение.",
                         availability: .noLicense)
        case .unavailable:
            RestoreError("Apple не предоставила эту версию для текущего аккаунта.", availability: .unavailable)
        case .rateLimit: RestoreError("Apple временно ограничила частоту запросов. Попробуй позже.")
        case .other: RestoreError(fallback)
        }
    }

    private static func tool(_ name: String) throws -> URL {
        guard let url = Bundle.main.url(forAuxiliaryExecutable: name) else {
            throw RestoreError("В сборке отсутствует компонент \(name). Переустанови приложение для Mac.")
        }
        return url
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(type, from: data) { return value }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).reversed().lazy
            .compactMap { try? decoder.decode(type, from: Data($0.utf8)) }.first
    }

    private static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval,
                            binaryOutput: Bool = false,
                            queue: DispatchQueue = .global(qos: .userInitiated)) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = binaryOutput ? FileHandle.nullDevice : pipe
                do {
                    try process.run()
                    let timer = DispatchWorkItem {
                        if process.isRunning { process.terminate() }
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    if process.terminationReason == .uncaughtSignal {
                        continuation.resume(throwing: RestoreError("Операция прервалась. Проверь соединение и повтори."))
                    } else {
                        continuation.resume(returning: CommandResult(data: data, status: process.terminationStatus))
                    }
                } catch {
                    continuation.resume(throwing: RestoreError("Не удалось запустить \(executable.lastPathComponent)."))
                }
            }
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
