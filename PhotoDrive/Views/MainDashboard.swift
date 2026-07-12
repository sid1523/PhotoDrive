import SwiftUI

struct MainDashboard: View {
    @EnvironmentObject private var configurationStore: NetworkConfigStore
    @EnvironmentObject private var pickerViewModel: PhotoPickerViewModel
    @EnvironmentObject private var transferManager: TransferManager

    @State private var showsPicker = false
    @State private var showsSettings = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        destinationHeader

                        if pickerViewModel.isImporting {
                            importingCard
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if transferManager.hasSuccessfulCompletion {
                            successState
                                .transition(.scale(scale: 0.96).combined(with: .opacity))
                        }

                        if pickerViewModel.selectedItems.isEmpty {
                            emptyState
                        } else {
                            selectionHeader

                            PhotoGridView(
                                items: pickerViewModel.selectedItems,
                                canRemove: transferManager.records.isEmpty && !transferManager.isRunning,
                                onRemove: pickerViewModel.remove
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomContentPadding)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("PhotoDrive")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showsPicker = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Select photos and videos")
                    .disabled(
                        pickerViewModel.isImporting ||
                        transferManager.isRunning ||
                        !transferManager.records.isEmpty
                    )

                    Button {
                        showsSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Server settings")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomDock
            }
            .sheet(isPresented: $showsPicker) {
                PhotoPickerView { results in
                    showsPicker = false
                    pickerViewModel.importResults(results)
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
                    .environmentObject(configurationStore)
            }
            .alert(
                "Some items could not be imported",
                isPresented: Binding(
                    get: { pickerViewModel.importError != nil },
                    set: { if !$0 { pickerViewModel.importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    pickerViewModel.importError = nil
                }
            } message: {
                Text(pickerViewModel.importError ?? "")
            }
            .animation(.snappy(duration: 0.3), value: pickerViewModel.isImporting)
            .animation(.snappy(duration: 0.3), value: transferManager.hasSuccessfulCompletion)
        }
    }

    private var destinationHeader: some View {
        HStack(spacing: 13) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 42, height: 42)
                .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(configurationStore.config.host)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text(configurationStore.config.destinationPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                showsSettings = true
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit destination")
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
        }
    }

    private var importingCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Preparing selected media", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(
                    pickerViewModel.importProgress,
                    format: .percent.precision(.fractionLength(0))
                )
                .font(.caption.weight(.semibold))
                .monospacedDigit()
            }

            ProgressView(value: pickerViewModel.importProgress)
                .tint(.blue)
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var selectionHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Selected")
                    .font(.title3.bold())

                Text(selectedBatchDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if transferManager.records.isEmpty {
                Button("Add More") {
                    showsPicker = true
                }
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .frame(width: 124, height: 124)

                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 7) {
                Text("Transfer your photo library")
                    .font(.title2.bold())

                Text("Choose photos and videos, review the batch, then send them directly to your Mac mini over local Wi-Fi.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            Button {
                showsPicker = true
            } label: {
                Label("Select Photos to Transfer", systemImage: "photo.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 56)
    }

    private var successState: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark")
                .font(.headline.bold())
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(.green, in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text("Transfer Complete")
                    .font(.headline)

                Text("\(transferManager.records.count) items are safely stored in \(configurationStore.config.destinationPath).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(15)
        .background(
            Color.green.opacity(0.11),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.green.opacity(0.24), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var bottomDock: some View {
        if !pickerViewModel.selectedItems.isEmpty || !transferManager.records.isEmpty {
            VStack(spacing: 10) {
                if !transferManager.records.isEmpty {
                    FloatingTransferCard()
                        .environmentObject(transferManager)
                }

                actionBar
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Divider().opacity(0.35)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if transferManager.isRunning {
                Button(role: .destructive) {
                    transferManager.cancel()
                } label: {
                    Label("Cancel", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

            } else if transferManager.hasSuccessfulCompletion {
                Button {
                    completeBatch()
                } label: {
                    Label("Done", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

            } else if transferManager.failedCount > 0 {
                Button(role: .destructive) {
                    clearBatch()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("Clear batch")

                Button {
                    transferManager.retryFailed(
                        config: configurationStore.config,
                        credentials: configurationStore.credentials
                    )
                } label: {
                    Label("Retry Failed", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

            } else {
                Button(role: .destructive) {
                    clearBatch()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("Clear selected media")

                Button {
                    startUpload()
                } label: {
                    Label("Upload", systemImage: "arrow.up.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(
                    pickerViewModel.selectedItems.isEmpty ||
                    pickerViewModel.isImporting
                )
            }
        }
        .padding(10)
        .background(
            Color(uiColor: .secondarySystemBackground).opacity(0.92),
            in: RoundedRectangle(cornerRadius: 17, style: .continuous)
        )
    }

    private var selectedBatchDescription: String {
        let count = pickerViewModel.selectedItems.count
        let bytes = pickerViewModel.selectedItems.reduce(Int64(0)) { $0 + $1.fileSize }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(count) item\(count == 1 ? "" : "s") • \(size)"
    }

    private var bottomContentPadding: CGFloat {
        if transferManager.records.isEmpty {
            return pickerViewModel.selectedItems.isEmpty ? 24 : 96
        }
        return 190
    }

    private func startUpload() {
        if configurationStore.config.validationError != nil {
            showsSettings = true
            return
        }

        do {
            try configurationStore.save()
            transferManager.start(
                items: pickerViewModel.selectedItems,
                config: configurationStore.config,
                credentials: configurationStore.credentials
            )
        } catch {
            showsSettings = true
        }
    }

    private func clearBatch() {
        pickerViewModel.clear()
        transferManager.reset()
    }

    private func completeBatch() {
        pickerViewModel.clear()
        transferManager.reset()
    }
}
