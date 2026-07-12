import Foundation

struct ServerHealth: Decodable, Sendable {
    let status: String
    let version: String
    let freeBytes: Int64
}

struct UploadProgress: Sendable {
    let uploadedBytes: Int64
    let totalBytes: Int64
    let bytesPerSecond: Double
}

enum UploadServiceError: LocalizedError, Sendable {
    case invalidConfiguration(String)
    case invalidResponse
    case server(status: Int, message: String, expectedOffset: Int64?)
    case unexpectedEndOfFile
    case invalidServerOffset
    case exhaustedRetries(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message):
            message
        case .invalidResponse:
            "The server returned an invalid response."
        case .server(let status, let message, _):
            "Server error \(status): \(message)"
        case .unexpectedEndOfFile:
            "The source file ended before the expected byte count."
        case .invalidServerOffset:
            "The server reported an invalid upload offset."
        case .exhaustedRetries(let message):
            "Upload retry limit reached: \(message)"
        }
    }
}

actor ResumableUploadService {
    static let shared = ResumableUploadService()

    private struct StartUploadRequest: Encodable {
        let clientFileID: String
        let filename: String
        let size: Int64
        let destination: String
        let contentType: String
    }

    private struct StartUploadResponse: Decodable {
        let uploadID: String
        let offset: Int64
        let completed: Bool
        let storedName: String
    }

    private struct ChunkResponse: Decodable {
        let offset: Int64
    }

    private struct CompletionResponse: Decodable {
        let storedName: String
        let size: Int64
    }

    private struct ServerErrorBody: Decodable {
        let error: String?
        let expectedOffset: Int64?
    }

    private let delegate: UploadSessionDelegate
    private let requestSession: URLSession
    private let uploadSession: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private init() {
        let delegate = UploadSessionDelegate()

        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 2

        self.delegate = delegate
        self.requestSession = URLSession(configuration: configuration)
        self.uploadSession = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    func health(
        config: NetworkConfig,
        credentials: ServerCredentials
    ) async throws -> ServerHealth {
        let request = try makeRequest(
            config: config,
            credentials: credentials,
            pathComponents: ["v1", "health"],
            method: "GET"
        )

        let (data, response) = try await requestSession.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(ServerHealth.self, from: data)
    }

    func upload(
        file: TransferFile,
        config: NetworkConfig,
        credentials: ServerCredentials,
        progress: @Sendable @escaping (UploadProgress) async -> Void
    ) async throws -> String {
        guard config.baseURL != nil else {
            throw UploadServiceError.invalidConfiguration(
                config.validationError ?? "Invalid server configuration."
            )
        }

        try Task.checkCancellation()

        let startBody = StartUploadRequest(
            clientFileID: file.id.uuidString.lowercased(),
            filename: file.filename,
            size: file.size,
            destination: file.destinationPath,
            contentType: file.contentType
        )

        let start: StartUploadResponse = try await sendJSON(
            config: config,
            credentials: credentials,
            pathComponents: ["v1", "uploads"],
            method: "POST",
            body: startBody
        )

        guard start.offset >= 0, start.offset <= file.size else {
            throw UploadServiceError.invalidServerOffset
        }

        if start.completed || start.offset == file.size {
            await progress(
                UploadProgress(
                    uploadedBytes: file.size,
                    totalBytes: file.size,
                    bytesPerSecond: 0
                )
            )
            return start.storedName
        }

        var confirmedOffset = start.offset
        let chunkSize = config.chunkSizeBytes

        while confirmedOffset < file.size {
            try Task.checkCancellation()

            let remaining = file.size - confirmedOffset
            let length = Int(min(Int64(chunkSize), remaining))
            let chunkURL = try stageChunk(
                sourceURL: file.sourceURL,
                offset: confirmedOffset,
                length: length
            )
            defer { try? FileManager.default.removeItem(at: chunkURL) }

            var attempt = 0
            var chunkCompleted = false

            while !chunkCompleted {
                try Task.checkCancellation()
                attempt += 1

                do {
                    var request = try makeRequest(
                        config: config,
                        credentials: credentials,
                        pathComponents: ["v1", "uploads", start.uploadID, "chunk"],
                        method: "PUT"
                    )
                    request.setValue(
                        String(confirmedOffset),
                        forHTTPHeaderField: "X-Upload-Offset"
                    )
                    request.setValue(
                        String(length),
                        forHTTPHeaderField: "X-Chunk-Length"
                    )
                    request.setValue(
                        "application/octet-stream",
                        forHTTPHeaderField: "Content-Type"
                    )

                    let relay = ChunkProgressRelay(
                        baseOffset: confirmedOffset,
                        totalBytes: file.size,
                        callback: progress
                    )

                    let (data, response) = try await uploadFile(
                        request: request,
                        fileURL: chunkURL,
                        onProgress: { sent, expected in
                            relay.receive(
                                bytesSentInChunk: sent,
                                expectedChunkBytes: expected
                            )
                        }
                    )

                    try validate(response: response, data: data)
                    let chunkResponse = try decoder.decode(ChunkResponse.self, from: data)

                    guard chunkResponse.offset >= confirmedOffset,
                          chunkResponse.offset <= file.size else {
                        throw UploadServiceError.invalidServerOffset
                    }

                    confirmedOffset = chunkResponse.offset
                    await progress(
                        UploadProgress(
                            uploadedBytes: confirmedOffset,
                            totalBytes: file.size,
                            bytesPerSecond: relay.currentSpeed
                        )
                    )
                    chunkCompleted = true
                } catch let error as UploadServiceError {
                    if case .server(_, _, let expectedOffset?) = error,
                       expectedOffset >= 0,
                       expectedOffset <= file.size {
                        confirmedOffset = expectedOffset
                        chunkCompleted = true
                        continue
                    }

                    guard attempt < 5, isTransient(error) else {
                        throw error
                    }
                    try await backoff(attempt: attempt)
                } catch {
                    guard attempt < 5, isTransient(error) else {
                        throw UploadServiceError.exhaustedRetries(
                            error.localizedDescription
                        )
                    }
                    try await backoff(attempt: attempt)
                }
            }
        }

        let completion: CompletionResponse = try await sendJSON(
            config: config,
            credentials: credentials,
            pathComponents: ["v1", "uploads", start.uploadID, "complete"],
            method: "POST",
            body: EmptyBody()
        )

        guard completion.size == file.size else {
            throw UploadServiceError.invalidResponse
        }

        await progress(
            UploadProgress(
                uploadedBytes: file.size,
                totalBytes: file.size,
                bytesPerSecond: 0
            )
        )
        return completion.storedName
    }

    private struct EmptyBody: Encodable {}

    private func sendJSON<Body: Encodable, Response: Decodable>(
        config: NetworkConfig,
        credentials: ServerCredentials,
        pathComponents: [String],
        method: String,
        body: Body
    ) async throws -> Response {
        var request = try makeRequest(
            config: config,
            credentials: credentials,
            pathComponents: pathComponents,
            method: method
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)

        let (data, response) = try await requestSession.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(Response.self, from: data)
    }

    private func makeRequest(
        config: NetworkConfig,
        credentials: ServerCredentials,
        pathComponents: [String],
        method: String
    ) throws -> URLRequest {
        guard var url = config.baseURL else {
            throw UploadServiceError.invalidConfiguration(
                config.validationError ?? "Invalid server URL."
            )
        }

        for component in pathComponents {
            url.appendPathComponent(component)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("PhotoDrive-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let basicValue = Data(
            "\(credentials.username):\(credentials.password)".utf8
        ).base64EncodedString()
        request.setValue("Basic \(basicValue)", forHTTPHeaderField: "Authorization")

        return request
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadServiceError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let body = try? decoder.decode(ServerErrorBody.self, from: data)
            let fallback = String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)

            throw UploadServiceError.server(
                status: httpResponse.statusCode,
                message: body?.error ?? fallback,
                expectedOffset: body?.expectedOffset
            )
        }
    }

    private func uploadFile(
        request: URLRequest,
        fileURL: URL,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = uploadSession.uploadTask(with: request, fromFile: fileURL)
            delegate.register(
                taskIdentifier: task.taskIdentifier,
                progress: onProgress
            ) { result in
                continuation.resume(with: result)
            }
            task.resume()
        }
    }

    private func stageChunk(
        sourceURL: URL,
        offset: Int64,
        length: Int
    ) throws -> URL {
        let chunkURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoDriveChunk-\(UUID().uuidString)")
            .appendingPathExtension("bin")

        guard FileManager.default.createFile(
            atPath: chunkURL.path,
            contents: nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let source = try FileHandle(forReadingFrom: sourceURL)
        let destination = try FileHandle(forWritingTo: chunkURL)

        defer {
            try? source.close()
            try? destination.close()
        }

        try source.seek(toOffset: UInt64(offset))

        var remaining = length
        let bufferSize = 256 * 1_024

        while remaining > 0 {
            let requested = min(bufferSize, remaining)
            guard let data = try source.read(upToCount: requested),
                  !data.isEmpty else {
                throw UploadServiceError.unexpectedEndOfFile
            }

            try destination.write(contentsOf: data)
            remaining -= data.count
        }

        try destination.synchronize()
        return chunkURL
    }

    private func isTransient(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .cannotConnectToHost,
                 .networkConnectionLost,
                 .notConnectedToInternet,
                 .dnsLookupFailed,
                 .cannotFindHost,
                 .resourceUnavailable:
                return true
            default:
                return false
            }
        }

        if let serviceError = error as? UploadServiceError,
           case .server(let status, _, _) = serviceError {
            return status == 408 || status == 429 || (500...599).contains(status)
        }

        return false
    }

    private func backoff(attempt: Int) async throws {
        let seconds = min(pow(2.0, Double(attempt - 1)), 8.0)
        try await Task.sleep(for: .seconds(seconds))
    }
}

private final class UploadSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Entry {
        var responseData = Data()
        let progress: @Sendable (Int64, Int64) -> Void
        let completion: @Sendable (Result<(Data, URLResponse), Error>) -> Void
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    func register(
        taskIdentifier: Int,
        progress: @Sendable @escaping (Int64, Int64) -> Void,
        completion: @Sendable @escaping (
            Result<(Data, URLResponse), Error>
        ) -> Void
    ) {
        lock.lock()
        entries[taskIdentifier] = Entry(
            progress: progress,
            completion: completion
        )
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        lock.lock()
        let progress = entries[task.taskIdentifier]?.progress
        lock.unlock()

        progress?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        lock.lock()
        if var entry = entries[dataTask.taskIdentifier] {
            entry.responseData.append(data)
            entries[dataTask.taskIdentifier] = entry
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let entry = entries.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        guard let entry else { return }

        if let error {
            entry.completion(.failure(error))
            return
        }

        guard let response = task.response else {
            entry.completion(.failure(UploadServiceError.invalidResponse))
            return
        }

        entry.completion(.success((entry.responseData, response)))
    }
}

private final class ChunkProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let baseOffset: Int64
    private let totalBytes: Int64
    private let callback: @Sendable (UploadProgress) async -> Void

    private var previousTime = CFAbsoluteTimeGetCurrent()
    private var previousBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    init(
        baseOffset: Int64,
        totalBytes: Int64,
        callback: @Sendable @escaping (UploadProgress) async -> Void
    ) {
        self.baseOffset = baseOffset
        self.totalBytes = totalBytes
        self.callback = callback
    }

    var currentSpeed: Double {
        lock.lock()
        defer { lock.unlock() }
        return smoothedSpeed
    }

    func receive(bytesSentInChunk: Int64, expectedChunkBytes: Int64) {
        let now = CFAbsoluteTimeGetCurrent()

        lock.lock()
        let timeDelta = max(now - previousTime, 0.001)
        let byteDelta = max(bytesSentInChunk - previousBytes, 0)
        let instantaneous = Double(byteDelta) / timeDelta

        if smoothedSpeed == 0 {
            smoothedSpeed = instantaneous
        } else {
            smoothedSpeed = (0.75 * smoothedSpeed) + (0.25 * instantaneous)
        }

        previousTime = now
        previousBytes = bytesSentInChunk
        let speed = smoothedSpeed
        lock.unlock()

        let uploaded = min(baseOffset + bytesSentInChunk, totalBytes)
        Task {
            await callback(
                UploadProgress(
                    uploadedBytes: uploaded,
                    totalBytes: totalBytes,
                    bytesPerSecond: speed
                )
            )
        }
    }
}
