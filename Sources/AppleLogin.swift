import Darwin
import Foundation
import SwiftUI

@MainActor
final class AppleLoginSession: ObservableObject {
    enum Phase: Equatable {
        case form
        case connecting
        case verification
        case checkingCode
        case cancelling
        case finished(String)
        case cancelled
    }

    @Published private(set) var phase = Phase.form
    @Published private(set) var error: String?
    private var process: Process?
    private var input: FileHandle?
    private var email = ""
    private var password = ""
    private var timeout: Task<Void, Never>?
    private var reasonForStopping: String?

    var isRunning: Bool { process != nil }

    func start(email: String, password: String, executable: URL) {
        guard process == nil else { return }
        guard !email.isEmpty, !password.isEmpty,
              email.utf8.count < 1024, password.utf8.count < 1024,
              !email.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            error = "Проверь адрес или номер телефона и пароль."
            return
        }

        do {
            try launch(executable)
            self.email = email
            self.password = password
            phase = .connecting
            error = nil
            startTimeout()
        } catch {
            self.error = "Не удалось запустить вход в аккаунт Apple."
        }
    }

    func submit(code: String) {
        guard phase == .verification, code.count == 6, AppTools.digitsOnly(code) else { return }
        phase = .checkingCode
        send(code)
        startTimeout()
    }

    func showError(_ message: String) {
        guard !isRunning else { return }
        error = message
    }

    func cancel() {
        guard let process else {
            phase = .cancelled
            return
        }
        phase = .cancelling
        if process.isRunning { process.terminate() }
    }

    private func launch(_ executable: URL) throws {
        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            throw RestoreError("Не удалось открыть канал для входа.")
        }
        let terminal = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let childInput = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        var settings = termios()
        guard fcntl(master, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(slave, F_SETFD, FD_CLOEXEC) != -1,
              tcgetattr(slave, &settings) == 0 else {
            throw RestoreError("Не удалось настроить канал для входа.")
        }
        cfmakeraw(&settings)
        guard tcsetattr(slave, TCSANOW, &settings) == 0 else {
            throw RestoreError("Не удалось отключить отображение ввода.")
        }

        let child = Process()
        let output = Pipe()
        child.executableURL = executable
        child.arguments = ["auth", "login", "--format", "json"]
        child.standardInput = childInput
        child.standardOutput = output
        child.standardError = output
        try child.run()
        try? childInput.close()
        process = child
        input = terminal

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var transcript = LoginTranscript()
            while true {
                let fragment = output.fileHandleForReading.availableData
                if fragment.isEmpty { break }
                for prompt in transcript.read(fragment) {
                    DispatchQueue.main.async { [weak self] in self?.respond(to: prompt) }
                }
            }
            child.waitUntilExit()
            let outcome = transcript.outcome(status: child.terminationStatus)
            DispatchQueue.main.async { [weak self] in self?.finish(outcome) }
        }
    }

    private func respond(to prompt: LoginTranscript.Prompt) {
        guard phase != .cancelling, reasonForStopping == nil else { return }
        switch prompt {
        case .email:
            send(email)
            email = ""
        case .password:
            send(password)
            password = ""
        case .code:
            phase = .verification
            startTimeout()
        case .keychainPassphrase:
            stopWithError("ipatool запросил пароль к локальному хранилищу. Разблокируй Связку ключей macOS и повтори вход.")
        }
    }

    private func send(_ value: String) {
        do {
            try input?.write(contentsOf: Data((value + "\n").utf8))
        } catch {
            stopWithError("Соединение с ipatool прервалось. Повтори вход.")
        }
    }

    private func startTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.stopWithError("Вход занял слишком много времени. Проверь подключение и повтори попытку.")
        }
    }

    private func stopWithError(_ message: String) {
        reasonForStopping = message
        if let process, process.isRunning { process.terminate() }
    }

    private func finish(_ outcome: LoginTranscript.Outcome) {
        timeout?.cancel()
        timeout = nil
        try? input?.close()
        input = nil
        process = nil
        email = ""
        password = ""
        let stopped = reasonForStopping
        reasonForStopping = nil

        if phase == .cancelling {
            phase = .cancelled
        } else if let stopped {
            error = stopped
            phase = .form
        } else {
            switch outcome {
            case .success(let account):
                phase = .finished(account)
            case .failure(let message):
                error = message
                phase = .form
            }
        }
    }
}

struct LoginTranscript {
    enum Prompt: String, CaseIterable {
        case email = "enter Apple ID (email address or phone number): "
        case password = "enter password: "
        case code = "enter 2FA code: "
        case keychainPassphrase = "enter passphrase to unlock "
    }

    enum Outcome: Equatable {
        case success(String)
        case failure(String)
    }

    private struct ResultLine: Decodable {
        let success: Bool?
        let email: String?
        let error: String?
    }

    private var pending = Data()
    private var account: String?
    private var failure: String?
    private var receivedPrompts: Set<Prompt> = []

    mutating func read(_ bytes: Data) -> [Prompt] {
        pending.append(bytes)
        var prompts: [Prompt] = []
        while !pending.isEmpty {
            if let prompt = Prompt.allCases.first(where: { pending.starts(with: $0.rawValue.utf8) }) {
                pending.removeFirst(prompt.rawValue.utf8.count)
                if receivedPrompts.insert(prompt).inserted { prompts.append(prompt) }
                continue
            }
            guard let end = pending.firstIndex(of: 10) else { break }
            let line = Data(pending[..<end])
            pending.removeSubrange(...end)
            guard let result = try? JSONDecoder().decode(ResultLine.self, from: line) else { continue }
            if result.success == true { account = result.email }
            if result.success == false { failure = result.error }
        }
        if pending.count > 16_384 { pending.removeAll() }
        return prompts
    }

    func outcome(status: Int32) -> Outcome {
        if status == 0, let account, !account.isEmpty { return .success(account) }
        let detail = failure?.lowercased() ?? ""
        if detail.contains("keychain") || detail.contains("keyring") {
            return .failure("Нет доступа к Связке ключей macOS. Разблокируй её и разреши доступ ipatool, если появится системный запрос.")
        }
        if receivedPrompts.contains(.code) && (detail.contains("code") || detail.contains("verification")) {
            return .failure("Apple не приняла код подтверждения. Начни вход заново и используй свежий код.")
        }
        if detail.contains("password") || detail.contains("credentials") || detail.contains("invalid username") {
            return .failure("Apple не приняла данные входа. Проверь Apple ID и пароль.")
        }
        return .failure("Не удалось войти в аккаунт Apple. Проверь данные входа и подключение к интернету.")
    }
}

struct AppleLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = AppleLoginSession()
    @State private var email: String
    @State private var password = ""
    @State private var code = ""
    @FocusState private var codeFocused: Bool
    let authenticated: (String) -> Void

    init(email: String?, authenticated: @escaping (String) -> Void) {
        _email = State(initialValue: email ?? "")
        self.authenticated = authenticated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Вход в аккаунт Apple", systemImage: "person.crop.circle")
                .font(.title2.weight(.semibold))
            if session.phase == .verification || session.phase == .checkingCode {
                Text("Введи шестизначный код с доверенного устройства или из сообщения Apple.")
                    .foregroundStyle(.secondary)
                SecureField("Код подтверждения", text: $code)
                    .focused($codeFocused)
                    .onSubmit(confirmCode)
                    .disabled(session.phase == .checkingCode)
            } else {
                TextField("Email или номер телефона", text: $email)
                    .textContentType(.username)
                    .disabled(session.isRunning)
                SecureField("Пароль Apple", text: $password)
                    .textContentType(.password)
                    .disabled(session.isRunning)
                    .onSubmit(start)
                Label("Вход выполняет ipatool. Он отправляет данные входа Apple и сохраняет пароль и токен в Связке ключей этого Mac. macOS может попросить разрешить доступ к Связке ключей.",
                      systemImage: "lock")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let error = session.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.primary)
            }
            HStack {
                if session.phase == .connecting || session.phase == .checkingCode || session.phase == .cancelling {
                    ProgressView().controlSize(.small)
                    Text(session.phase == .cancelling ? "Отменяю…" : "Жду ответа Apple…")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Отмена") { session.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.phase == .cancelling)
                if session.phase == .verification || session.phase == .checkingCode {
                    Button("Подтвердить", action: confirmCode)
                        .keyboardShortcut(.defaultAction)
                        .disabled(code.count != 6 || !AppTools.digitsOnly(code))
                } else {
                    Button("Войти", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.isRunning || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 455)
        .interactiveDismissDisabled(session.isRunning)
        .onChange(of: session.phase) { _, phase in
            switch phase {
            case .verification: codeFocused = true
            case .finished(let account):
                authenticated(account)
                dismiss()
            case .cancelled: dismiss()
            default: break
            }
        }
        .onDisappear {
            password = ""
            code = ""
            if session.isRunning { session.cancel() }
        }
    }

    private func start() {
        guard !session.isRunning, !password.isEmpty else { return }
        defer { password = "" }
        do {
            let executable = try AppTools.loginExecutable()
            session.start(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                          password: password, executable: executable)
        } catch {
            session.showError(error.localizedDescription)
        }
    }

    private func confirmCode() {
        guard code.count == 6, AppTools.digitsOnly(code) else { return }
        session.submit(code: code)
        code = ""
    }
}
