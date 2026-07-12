import Foundation
import UIKit
import UniformTypeIdentifiers

enum MediaKind: String, Sendable {
    case image
    case video

    var systemImageName: String {
        switch self {
        case .image: "photo.fill"
        case .video: "video.fill"
        }
    }
}

struct SelectedMedia: Identifiable {
    let id: UUID
    let displayName: String
    let localFileURL: URL
    let fileSize: Int64
    let typeIdentifier: String
    let kind: MediaKind
    let durationSeconds: Double?
    let thumbnail: UIImage

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedDuration: String? {
        guard let durationSeconds,
              durationSeconds.isFinite,
              durationSeconds >= 0 else {
            return nil
        }

        let totalSeconds = Int(durationSeconds.rounded())
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }

        return String(format: "%d:%02d", minutes, seconds)
    }

    var highResolutionBadge: String? {
        let type = UTType(typeIdentifier)
        let fileExtension = localFileURL.pathExtension.lowercased()
        let rawExtensions: Set<String> = [
            "dng", "cr2", "cr3", "nef", "arw", "orf", "raf", "rw2"
        ]

        if type?.conforms(to: .rawImage) == true || rawExtensions.contains(fileExtension) {
            return "RAW"
        }

        if type?.conforms(to: .heic) == true || ["heic", "heif"].contains(fileExtension) {
            return "HEIC"
        }

        return nil
    }

    func transferFile(destinationPath: String) -> TransferFile {
        let contentType = UTType(typeIdentifier)?.preferredMIMEType ?? "application/octet-stream"
        return TransferFile(
            id: id,
            filename: displayName,
            sourceURL: localFileURL,
            size: fileSize,
            contentType: contentType,
            destinationPath: destinationPath
        )
    }
}

struct TransferFile: Identifiable, Sendable {
    let id: UUID
    let filename: String
    let sourceURL: URL
    let size: Int64
    let contentType: String
    let destinationPath: String
}
