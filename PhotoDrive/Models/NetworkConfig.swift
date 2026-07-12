import Foundation

struct NetworkConfig: Codable, Equatable, Sendable {
    var useTLS = false
    var host = "mac-mini.local"
    var port = 8787
    var destinationPath = "iPhone Uploads"
    var username = "photosink"
    var chunkSizeMB = 16
    var maxConcurrentUploads = 2

    var baseURL: URL? {
        let cleanHost = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !cleanHost.isEmpty, (1...65_535).contains(port) else {
            return nil
        }

        var components = URLComponents()
        components.scheme = useTLS ? "https" : "http"
        components.host = cleanHost
        components.port = port
        return components.url
    }

    var validationError: String? {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a server hostname or IP address."
        }
        if !(1...65_535).contains(port) {
            return "The server port must be between 1 and 65,535."
        }
        if destinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a destination folder."
        }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a username."
        }
        if !(4...64).contains(chunkSizeMB) {
            return "Chunk size must be between 4 MB and 64 MB."
        }
        if !(1...2).contains(maxConcurrentUploads) {
            return "Concurrent uploads must be 1 or 2."
        }
        return nil
    }

    var chunkSizeBytes: Int {
        chunkSizeMB * 1_024 * 1_024
    }
}

struct ServerCredentials: Sendable {
    let username: String
    let password: String
}
