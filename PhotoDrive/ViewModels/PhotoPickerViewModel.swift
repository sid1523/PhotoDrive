import AVFoundation
import Foundation
import PhotosUI
import QuickLookThumbnailing
import UIKit
import UniformTypeIdentifiers

@MainActor
final class PhotoPickerViewModel: ObservableObject {
    @Published private(set) var selectedItems: [SelectedMedia] = []
    @Published private(set) var isImporting = false
    @Published private(set) var importProgress = 0.0
    @Published var importError: String?

    private let exportDirectory: URL

    init() {
        exportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoDrivePickerExports", isDirectory: true)

        try? FileManager.default.createDirectory(
            at: exportDirectory,
            withIntermediateDirectories: true
        )
    }

    func importResults(_ results: [PHPickerResult]) {
        guard !results.isEmpty else { return }

        Task {
            isImporting = true
            importProgress = 0
            importError = nil

            var failures: [String] = []

            for (index, result) in results.enumerated() {
                do {
                    let media = try await materialize(result)
                    selectedItems.append(media)
                } catch {
                    failures.append(error.localizedDescription)
                }

                importProgress = Double(index + 1) / Double(results.count)
            }

            isImporting = false
            HapticFeedback.selectionChanged()

            if !failures.isEmpty {
                importError = failures.joined(separator: "\n")
            }
        }
    }

    func remove(_ item: SelectedMedia) {
        selectedItems.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: item.localFileURL)
        HapticFeedback.selectionChanged()
    }

    func clear() {
        let urls = selectedItems.map(\.localFileURL)
        selectedItems.removeAll()
        urls.forEach { try? FileManager.default.removeItem(at: $0) }
        HapticFeedback.selectionChanged()
    }

    private func materialize(_ result: PHPickerResult) async throws -> SelectedMedia {
        let provider = result.itemProvider

        guard let typeIdentifier = preferredTypeIdentifier(from: provider),
              let type = UTType(typeIdentifier) else {
            throw PickerImportError.unsupportedType
        }

        let id = UUID()
        let copiedURL = try await copyFileRepresentation(
            provider: provider,
            typeIdentifier: typeIdentifier,
            itemID: id
        )

        let size = try fileSize(at: copiedURL)
        let kind: MediaKind = type.conforms(to: .movie) ? .video : .image
        let displayName = makeDisplayName(
            provider: provider,
            copiedURL: copiedURL,
            type: type
        )
        let duration = kind == .video ? await videoDuration(at: copiedURL) : nil
        let thumbnail = await makeThumbnail(for: copiedURL, kind: kind)

        return SelectedMedia(
            id: id,
            displayName: displayName,
            localFileURL: copiedURL,
            fileSize: size,
            typeIdentifier: typeIdentifier,
            kind: kind,
            durationSeconds: duration,
            thumbnail: thumbnail
        )
    }

    private func preferredTypeIdentifier(from provider: NSItemProvider) -> String? {
        if let movie = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .movie) == true
        }) {
            return movie
        }

        return provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        })
    }

    private func copyFileRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        itemID: UUID
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(
                forTypeIdentifier: typeIdentifier
            ) { [exportDirectory] temporaryURL, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let temporaryURL else {
                    continuation.resume(throwing: PickerImportError.missingFile)
                    return
                }

                let fileExtension = temporaryURL.pathExtension
                var destination = exportDirectory
                    .appendingPathComponent(itemID.uuidString)

                if !fileExtension.isEmpty {
                    destination.appendPathExtension(fileExtension)
                }

                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(
                        at: temporaryURL,
                        to: destination
                    )
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func fileSize(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes[.size] as? NSNumber else {
            throw PickerImportError.missingFileSize
        }
        return number.int64Value
    }

    private func makeDisplayName(
        provider: NSItemProvider,
        copiedURL: URL,
        type: UTType
    ) -> String {
        var name = provider.suggestedName?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if name?.isEmpty != false {
            name = copiedURL.lastPathComponent
        }

        guard var resolvedName = name else {
            return "Media-\(UUID().uuidString)"
        }

        let existingExtension = (resolvedName as NSString).pathExtension
        if existingExtension.isEmpty,
           let preferredExtension = type.preferredFilenameExtension {
            resolvedName += ".\(preferredExtension)"
        }

        return resolvedName
    }

    private func videoDuration(at url: URL) async -> Double? {
        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
        )

        do {
            let duration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(duration)
            return seconds.isFinite && seconds >= 0 ? seconds : nil
        } catch {
            return nil
        }
    }

    private func makeThumbnail(
        for url: URL,
        kind: MediaKind
    ) async -> UIImage {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 640, height: 640),
            scale: UIScreen.main.scale,
            representationTypes: .thumbnail
        )

        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(
                for: request
            ) { thumbnail, _ in
                let fallback = UIImage(
                    systemName: kind == .video ? "video.fill" : "photo.fill"
                ) ?? UIImage()

                continuation.resume(returning: thumbnail?.uiImage ?? fallback)
            }
        }
    }
}

enum PickerImportError: LocalizedError {
    case unsupportedType
    case missingFile
    case missingFileSize

    var errorDescription: String? {
        switch self {
        case .unsupportedType:
            "The selected item does not provide an image or video file."
        case .missingFile:
            "Photos did not return a file for the selected item."
        case .missingFileSize:
            "The selected file size could not be determined."
        }
    }
}
