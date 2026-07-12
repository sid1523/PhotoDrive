import Foundation

@MainActor
final class NetworkConfigStore: ObservableObject {
    enum ConnectionState: Equatable {
        case idle
        case connecting
        case connected(String)
        case failed(String)
    }

    @Published var config: NetworkConfig
    @Published var password: String
    @Published private(set) var connectionState: ConnectionState = .idle

    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private let prompter = LocalNetworkPermissionPrompter()

    private static let configKey = "PhotoDrive.NetworkConfig.v1"
    private static let passwordAccount = "PhotoDrive.ServerPassword"

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.defaults = defaults
        self.keychain = keychain

        if let data = defaults.data(forKey: Self.configKey),
           let saved = try? JSONDecoder().decode(NetworkConfig.self, from: data) {
            config = saved
        } else {
            config = NetworkConfig()
        }

        do {
            if let storedData = try keychain.data(account: Self.passwordAccount),
               let storedPassword = String(data: storedData, encoding: .utf8) {
                password = storedPassword
            } else {
                password = ""
            }
        } catch {
            password = ""
        }
    }

    var credentials: ServerCredentials {
        ServerCredentials(username: config.username, password: password)
    }

    func save() throws {
        if let validationError = config.validationError {
            throw ConfigurationError.invalid(validationError)
        }

        let encoded = try JSONEncoder().encode(config)
        defaults.set(encoded, forKey: Self.configKey)
        try keychain.set(Data(password.utf8), account: Self.passwordAccount)
    }

    func resetConnectionState() {
        connectionState = .idle
    }

    func testConnection() async {
        connectionState = .connecting
        prompter.triggerPromptIfNeeded()

        do {
            if let validationError = config.validationError {
                throw ConfigurationError.invalid(validationError)
            }

            let health = try await ResumableUploadService.shared.health(
                config: config,
                credentials: credentials
            )

            let freeSpace = ByteCountFormatter.string(
                fromByteCount: health.freeBytes,
                countStyle: .file
            )
            connectionState = .connected("Connected • \(freeSpace) free")
        } catch {
            connectionState = .failed(error.localizedDescription)
        }
    }
}

enum ConfigurationError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        }
    }
}
