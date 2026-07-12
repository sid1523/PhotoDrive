import SwiftUI

struct PhotoGridView: View {
    let items: [SelectedMedia]
    let canRemove: Bool
    let onRemove: (SelectedMedia) -> Void

    @EnvironmentObject private var transferManager: TransferManager

    private let columns = [
        GridItem(.adaptive(minimum: 106, maximum: 180), spacing: 4)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(items) { item in
                MediaTile(
                    item: item,
                    record: transferManager.record(for: item.id),
                    canRemove: canRemove,
                    onRemove: { onRemove(item) }
                )
            }
        }
        .animation(.snappy(duration: 0.25), value: items.map(\.id))
    }
}

private struct MediaTile: View {
    let item: SelectedMedia
    let record: TransferManager.Record?
    let canRemove: Bool
    let onRemove: () -> Void

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)

            Image(uiImage: item.thumbnail)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            LinearGradient(
                colors: [.clear, .black.opacity(0.46)],
                startPoint: .center,
                endPoint: .bottom
            )

            overlayBadges
            transferOverlay
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(borderColor, lineWidth: borderWidth)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
    }

    private var overlayBadges: some View {
        VStack {
            HStack(alignment: .top) {
                metadataPill(item.formattedSize, systemImage: nil)

                Spacer()

                if canRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.black.opacity(0.58), in: Circle())
                            .overlay {
                                Circle().stroke(.white.opacity(0.28), lineWidth: 0.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(item.displayName)")
                }
            }

            Spacer()

            HStack(alignment: .bottom) {
                if item.kind == .video {
                    metadataPill(
                        item.formattedDuration ?? "Video",
                        systemImage: "video.fill"
                    )
                }

                Spacer()

                if let badge = item.highResolutionBadge {
                    metadataPill(badge, systemImage: nil)
                }
            }
        }
        .padding(7)
    }

    @ViewBuilder
    private var transferOverlay: some View {
        if let record {
            switch record.status {
            case .queued:
                EmptyView()

            case .uploading:
                ZStack {
                    Color.black.opacity(0.18)

                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.28), lineWidth: 3)

                        Circle()
                            .trim(from: 0, to: record.progress)
                            .stroke(
                                .white,
                                style: StrokeStyle(
                                    lineWidth: 3,
                                    lineCap: .round
                                )
                            )
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.2), value: record.progress)

                        Text(record.progress, format: .percent.precision(.fractionLength(0)))
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .monospacedDigit()
                    }
                    .frame(width: 48, height: 48)
                    .padding(8)
                    .background(.black.opacity(0.42), in: Circle())
                }

            case .succeeded:
                statusSymbol(
                    "checkmark",
                    foreground: .white,
                    background: .green
                )

            case .failed:
                statusSymbol(
                    "exclamationmark",
                    foreground: .white,
                    background: .red
                )
            }
        }
    }

    private func metadataPill(
        _ text: String,
        systemImage: String?
    ) -> some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.black.opacity(0.48), in: Capsule())
        .overlay {
            Capsule().stroke(.white.opacity(0.16), lineWidth: 0.5)
        }
    }

    private func statusSymbol(
        _ symbol: String,
        foreground: Color,
        background: Color
    ) -> some View {
        Image(systemName: symbol)
            .font(.headline.bold())
            .foregroundStyle(foreground)
            .frame(width: 38, height: 38)
            .background(background.opacity(0.92), in: Circle())
            .overlay {
                Circle().stroke(.white.opacity(0.55), lineWidth: 1)
            }
            .shadow(radius: 5, y: 2)
    }

    private var borderColor: Color {
        guard let record else { return .white.opacity(0.12) }

        switch record.status {
        case .queued:
            return .white.opacity(0.12)
        case .uploading:
            return .white.opacity(0.75)
        case .succeeded:
            return .green.opacity(0.95)
        case .failed:
            return .red.opacity(0.95)
        }
    }

    private var borderWidth: CGFloat {
        guard let record else { return 0.5 }
        switch record.status {
        case .queued: 0.5
        case .uploading, .succeeded, .failed: 2
        }
    }

    private var accessibilityLabel: String {
        var components = [item.displayName, item.formattedSize]

        if let duration = item.formattedDuration {
            components.append("duration \(duration)")
        }

        if let format = item.highResolutionBadge {
            components.append(format)
        }

        return components.joined(separator: ", ")
    }

    private var accessibilityHint: String {
        guard let record else {
            return canRemove ? "Use the remove button to deselect this item." : ""
        }

        switch record.status {
        case .queued:
            return "Waiting to upload."
        case .uploading:
            return "Upload \(Int(record.progress * 100)) percent complete."
        case .succeeded:
            return "Upload completed."
        case .failed(let message):
            return "Upload failed. \(message)"
        }
    }
}
