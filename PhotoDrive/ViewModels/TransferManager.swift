import Foundation

@MainActor
final class TransferManager: ObservableObject {
    struct Record: Identifiable {
        enum Status: Equatable {
            case queued
            case uploading
            case succeeded(remoteName: String)
            case failed(message: String)

            var isFailed: Bool {
                if case .failed = self { return true }
                return false
            }

            var isUploading: Bool {
                self == .uploading
            }

            var isSucceeded: Bool {
                if case .succeeded = self { return true }
                return false
            }
        }

        let id: UUID
        let position: Int
        let filename: String
        let totalBytes: Int64
        var uploadedBytes: Int64
        var bytesPerSecond: Double
        var status: Status

        var progress: Double {
            guard totalBytes > 0 else { return 0 }
            return min(max(Double(uploadedBytes) / Double(totalBytes), 0), 1)
        }
    }

    private enum Outcome: Sendable {
        case success(id: UUID, remoteName: String)
        case failure(id: UUID, message: String, isCritical: Bool)
    }

    @Published private(set) var records: [Record] = []
    @Published private(set) var isRunning = false

    private var filesByID: [UUID: TransferFile] = [:]
    private var activeTask: Task<Void, Never>?
    private var emittedCriticalErrorHaptic = false

    var totalBytes: Int64 {
        records.reduce(Int64(0)) { $0 + $1.totalBytes }
    }

    var uploadedBytes: Int64 {
        records.reduce(Int64(0)) {
            $0 + min($1.uploadedBytes, $1.totalBytes)
        }
    }

    var remainingBytes: Int64 {
        max(totalBytes - uploadedBytes, 0)
    }

    var overallProgress: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(uploadedBytes) / Double(totalBytes)
    }

    var aggregateSpeed: Double {
        records
            .filter { $0.status.isUploading }
            .reduce(0) { $0 + $1.bytesPerSecond }
    }

    var estimatedSecondsRemaining: TimeInterval? {
        guard isRunning, aggregateSpeed > 1 else { return nil }
        return Double(remainingBytes) / aggregateSpeed
    }

    var completedCount: Int {
        records.filter { $0.status.isSucceeded }.count
    }

    var failedCount: Int {
        records.filter { $0.status.isFailed }.count
    }

    var activeCount: Int {
        records.filter { $0.status.isUploading }.count
    }

    var presentedItemCount: Int {
        min(completedCount + failedCount + activeCount, records.count)
    }

    var hasSuccessfulCompletion: Bool {
        !records.isEmpty &&
        !isRunning &&
        failedCount == 0 &&
        completedCount == records.count
    }

    var summaryText: String {
        if isRunning {
            return "Uploading \(presentedItemCount) of \(records.count) items…"
        }

        if hasSuccessfulCompletion {
            return "\(records.count) item\(records.count == 1 ? "" : "s") transferred"
        }

        if failedCount > 0 {
            return "\(completedCount) of \(records.count) transferred • \(failedCount) failed"
        }

        if !records.isEmpty {
            return "Ready to transfer \(records.count) item\(records.count == 1 ? "" : "s")"
        }

        return "Ready to upload"
    }

    var progressDetailText: String {
        let transferred = ByteCountFormatter.string(
            fromByteCount: uploadedBytes,
            countStyle: .file
        )
        let total = ByteCountFormatter.string(
            fromByteCount: totalBytes,
            countStyle: .file
        )
        let speed = formattedSpeed(aggregateSpeed)
        let eta = formattedETA(estimatedSecondsRemaining)

        if isRunning {
            return "\(transferred) of \(total) • \(speed) • \(eta)"
        }

        if hasSuccessfulCompletion {
            return "\(total) transferred • Complete"
        }

        if failedCount > 0 {
            return "\(transferred) of \(total) • \(failedCount) item\(failedCount == 1 ? "" : "s") need attention"
        }

        return "\(total) selected"
    }

    var activeFilename: String? {
        records.first(where: { $0.status.isUploading })?.filename
    }

    func record(for id: UUID) -> Record? {
        records.first { $0.id == id }
    }

    func start(
        items: [SelectedMedia],
        config: NetworkConfig,
        credentials: ServerCredentials
    ) {
        guard !isRunning, !items.isEmpty else { return }

        let files = items.map {
            $0.transferFile(destinationPath: config.destinationPath)
        }

        filesByID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
        records = files.enumerated().map { index, file in
            Record(
                id: file.id,
                position: index,
                filename: file.filename,
                totalBytes: file.size,
                uploadedBytes: 0,
                bytesPerSecond: 0,
                status: .queued
            )
        }

        run(files: files, config: config, credentials: credentials)
    }

    func retryFailed(
        config: NetworkConfig,
        credentials: ServerCredentials
    ) {
        guard !isRunning else { return }

        let failedIDs = Set(
            records
                .filter { $0.status.isFailed }
                .map(\.id)
        )
        let files = failedIDs.compactMap { filesByID[$0] }

        guard !files.isEmpty else { return }

        for index in records.indices where failedIDs.contains(records[index].id) {
            var record = records[index]
            record.status = .queued
            record.bytesPerSecond = 0
            records[index] = record
        }

        run(files: files, config: config, credentials: credentials)
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isRunning = false

        for index in records.indices {
            switch records[index].status {
            case .queued, .uploading:
                var record = records[index]
                record.status = .failed(message: "Cancelled")
                record.bytesPerSecond = 0
                records[index] = record
            case .succeeded, .failed:
                break
            }
        }
    }

    func reset() {
        guard !isRunning else { return }
        records = []
        filesByID = [:]
        emittedCriticalErrorHaptic = false
    }

    private func run(
        files: [TransferFile],
        config: NetworkConfig,
        credentials: ServerCredentials
    ) {
        isRunning = true
        emittedCriticalErrorHaptic = false
        HapticFeedback.batchStarted()

        let concurrency = min(max(config.maxConcurrentUploads, 1), 2)
        let service = ResumableUploadService.shared

        activeTask = Task { [weak self] in
            guard let self else { return }

            await withTaskGroup(of: Outcome.self) { group in
                var nextIndex = 0
                let initialCount = min(concurrency, files.count)

                for _ in 0..<initialCount {
                    let file = files[nextIndex]
                    nextIndex += 1
                    self.markUploading(file.id)

                    group.addTask {
                        await Self.performUpload(
                            service: service,
                            file: file,
                            config: config,
                            credentials: credentials,
                            manager: self
                        )
                    }
                }

                while let outcome = await group.next() {
                    self.apply(outcome)

                    if nextIndex < files.count, !Task.isCancelled {
                        let file = files[nextIndex]
                        nextIndex += 1
                        self.markUploading(file.id)

                        group.addTask {
                            await Self.performUpload(
                                service: service,
                                file: file,
                                config: config,
                                credentials: credentials,
                                manager: self
                            )
                        }
                    }
                }
            }

            self.isRunning = false
            self.activeTask = nil

            if self.hasSuccessfulCompletion {
                HapticFeedback.batchSucceeded()
            }
        }
    }

    private nonisolated static func performUpload(
        service: ResumableUploadService,
        file: TransferFile,
        config: NetworkConfig,
        credentials: ServerCredentials,
        manager: TransferManager
    ) async -> Outcome {
        do {
            let remoteName = try await service.upload(
                file: file,
                config: config,
                credentials: credentials
            ) { progress in
                await manager.apply(progress, to: file.id)
            }

            return .success(id: file.id, remoteName: remoteName)
        } catch is CancellationError {
            return .failure(
                id: file.id,
                message: "Cancelled",
                isCritical: false
            )
        } catch {
            return .failure(
                id: file.id,
                message: error.localizedDescription,
                isCritical: true
            )
        }
    }

    private func markUploading(_ id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        var record = records[index]
        record.status = .uploading
        record.bytesPerSecond = 0
        records[index] = record
    }

    private func apply(_ progress: UploadProgress, to id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        var record = records[index]
        record.uploadedBytes = progress.uploadedBytes
        record.bytesPerSecond = progress.bytesPerSecond
        records[index] = record
    }

    private func apply(_ outcome: Outcome) {
        let id: UUID
        switch outcome {
        case .success(let outcomeID, _), .failure(let outcomeID, _, _):
            id = outcomeID
        }

        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        var record = records[index]
        record.bytesPerSecond = 0

        switch outcome {
        case .success(_, let remoteName):
            record.uploadedBytes = record.totalBytes
            record.status = .succeeded(remoteName: remoteName)

        case .failure(_, let message, let isCritical):
            record.status = .failed(message: message)

            if isCritical, !emittedCriticalErrorHaptic {
                emittedCriticalErrorHaptic = true
                HapticFeedback.criticalError()
            }
        }

        records[index] = record
    }

    private func formattedSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "Estimating speed" }

        let megabytesPerSecond = bytesPerSecond / 1_048_576
        if megabytesPerSecond >= 10 {
            return String(format: "%.0f MB/s", megabytesPerSecond)
        }
        return String(format: "%.1f MB/s", megabytesPerSecond)
    }

    private func formattedETA(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else {
            return "Estimating time"
        }

        let rounded = Int(seconds.rounded(.up))

        if rounded < 60 {
            return "\(max(rounded, 1)) sec remaining"
        }

        if rounded < 3_600 {
            let minutes = Int(ceil(Double(rounded) / 60))
            return "\(minutes) min\(minutes == 1 ? "" : "s") remaining"
        }

        let hours = rounded / 3_600
        let minutes = (rounded % 3_600) / 60
        return minutes == 0
            ? "\(hours) hr remaining"
            : "\(hours) hr \(minutes) min remaining"
    }
}
