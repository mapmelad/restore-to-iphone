import Foundation

struct InstallJob: Identifiable {
    enum State: Equatable {
        case queued
        case downloading
        case waitingForPhone
        case installing
        case installed
        case failed(String)

        var isActive: Bool {
            switch self {
            case .queued, .downloading, .waitingForPhone, .installing: true
            case .installed, .failed: false
            }
        }

        var label: String {
            switch self {
            case .queued: "В очереди"
            case .downloading: "Скачивается"
            case .waitingForPhone: "Ожидает iPhone"
            case .installing: "Устанавливается"
            case .installed: "Установлено"
            case .failed: "Ошибка"
            }
        }
    }

    let id = UUID()
    let app: CatalogApp
    var phone: Phone?
    var state = State.queued
    var package: IPA?
}
