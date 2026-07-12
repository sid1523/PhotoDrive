import SwiftUI

struct FloatingTransferCard: View {
    @EnvironmentObject private var transferManager: TransferManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                statusIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(transferManager.summaryText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let activeFilename = transferManager.activeFilename,
                       transferManager.isRunning {
                        Text(activeFilename)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(
                    transferManager.overallProgress,
                    format: .percent.precision(.fractionLength(0))
                )
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            }

            ProgressView(value: transferManager.overallProgress)
                .progressViewStyle(.linear)
                .tint(progressTint)
                .animation(
                    .linear(duration: 0.18),
                    value: transferManager.overallProgress
                )

            Text(transferManager.progressDetailText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusIcon: some View {
        if transferManager.isRunning {
            Image(systemName: "arrow.up")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.blue, in: Circle())
        } else if transferManager.hasSuccessfulCompletion {
            Image(systemName: "checkmark")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.green, in: Circle())
        } else if transferManager.failedCount > 0 {
            Image(systemName: "exclamationmark")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.red, in: Circle())
        } else {
            Image(systemName: "externaldrive.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.secondary, in: Circle())
        }
    }

    private var progressTint: Color {
        if transferManager.failedCount > 0, !transferManager.isRunning {
            return .red
        }
        if transferManager.hasSuccessfulCompletion {
            return .green
        }
        return .blue
    }
}
