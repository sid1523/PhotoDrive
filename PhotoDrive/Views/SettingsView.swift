import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: NetworkConfigStore

    @State private var saveMessage: String?
    @State private var showsPassword = false
    @State private var originalConfig: NetworkConfig?
    @State private var originalPassword: String?
    @State private var didSave = false
    @StateObject private var bonjourDiscovery = BonjourDiscoveryService()

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        connectionCard

                        nearbyServersCard

                        SettingsCard(
                            title: "Destination",
                            subtitle: "The Mac mini and external-drive folder used for transfers."
                        ) {
                            SettingsField(
                                title: "Host",
                                systemImage: "desktopcomputer"
                            ) {
                                TextField(
                                    "mac-mini.local or 192.168.1.20",
                                    text: $store.config.host
                                )
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                            }

                            fieldDivider

                            SettingsField(
                                title: "Port",
                                systemImage: "number"
                            ) {
                                TextField(
                                    "8787",
                                    value: $store.config.port,
                                    format: .number
                                )
                                .keyboardType(.numberPad)
                            }

                            fieldDivider

                            SettingsField(
                                title: "Folder",
                                systemImage: "folder"
                            ) {
                                TextField(
                                    "2026/iPhone",
                                    text: $store.config.destinationPath
                                )
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            }

                            fieldDivider

                            Toggle(isOn: $store.config.useTLS) {
                                Label("Use HTTPS", systemImage: "lock.shield")
                                    .font(.subheadline.weight(.medium))
                            }
                            .tint(.blue)
                            .padding(.vertical, 3)
                        }

                        SettingsCard(
                            title: "Authentication",
                            subtitle: authenticationFootnote
                        ) {
                            SettingsField(
                                title: "Username",
                                systemImage: "person"
                            ) {
                                TextField("photosink", text: $store.config.username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }

                            fieldDivider

                            SettingsField(
                                title: "Password",
                                systemImage: "key"
                            ) {
                                HStack(spacing: 8) {
                                    Group {
                                        if showsPassword {
                                            TextField("Password", text: $store.password)
                                        } else {
                                            SecureField("Password", text: $store.password)
                                        }
                                    }
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()

                                    Button {
                                        showsPassword.toggle()
                                    } label: {
                                        Image(systemName: showsPassword ? "eye.slash" : "eye")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(showsPassword ? "Hide password" : "Show password")
                                }
                            }
                        }

                        SettingsCard(
                            title: "Transfer Performance",
                            subtitle: "Two concurrent uploads are faster on strong Wi-Fi; one is gentler on busy networks."
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("Concurrent files", systemImage: "arrow.up.arrow.up")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(store.config.maxConcurrentUploads)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }

                                Picker(
                                    "Concurrent files",
                                    selection: $store.config.maxConcurrentUploads
                                ) {
                                    Text("1 File").tag(1)
                                    Text("2 Files").tag(2)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                            }

                            fieldDivider

                            Stepper(
                                value: $store.config.chunkSizeMB,
                                in: 4...64,
                                step: 4
                            ) {
                                HStack {
                                    Label("Chunk size", systemImage: "square.stack.3d.up")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text("\(store.config.chunkSizeMB) MB")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }

                        if let saveMessage {
                            Text(saveMessage)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Server Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        restoreOriginalValues()
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveAndDismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .animation(.snappy(duration: 0.25), value: saveMessage)
            .onAppear {
                if originalConfig == nil {
                    originalConfig = store.config
                    originalPassword = store.password
                }
            }
            .onDisappear {
                bonjourDiscovery.stop()
                if !didSave {
                    restoreOriginalValues()
                }
            }
        }
    }

    private var nearbyServersCard: some View {
        SettingsCard(
            title: "Nearby Servers",
            subtitle: "Bonjour discovery is optional. You can always enter a hostname or IP address manually."
        ) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(discoveryTitle)
                        .font(.subheadline.weight(.medium))
                    Text(discoverySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    bonjourDiscovery.start()
                } label: {
                    if case .searching = bonjourDiscovery.state {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Scan for nearby PhotoSink servers")
            }

            if !bonjourDiscovery.servers.isEmpty {
                Divider()

                VStack(spacing: 0) {
                    ForEach(Array(bonjourDiscovery.servers.enumerated()), id: \.element.id) { index, server in
                        Button {
                            select(server)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: server.useTLS ? "lock.shield.fill" : "externaldrive.connected.to.line.below")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(server.useTLS ? .green : .blue)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(server.endpointDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospaced()
                                }

                                Spacer()

                                if server.host == store.config.host,
                                   server.port == store.config.port {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)

                        if index < bonjourDiscovery.servers.count - 1 {
                            Divider()
                                .padding(.leading, 40)
                        }
                    }
                }
            }
        }
    }

    private var discoveryTitle: String {
        switch bonjourDiscovery.state {
        case .idle:
            "Find your Mac mini automatically"
        case .searching:
            "Searching the local network…"
        case .found(let count):
            "Found \(count) server\(count == 1 ? "" : "s")"
        case .failed:
            "Automatic discovery unavailable"
        }
    }

    private var discoverySubtitle: String {
        switch bonjourDiscovery.state {
        case .idle:
            "Scan for services advertising _photosink._tcp."
        case .searching:
            "Keep the Mac mini and iPhone on the same Wi-Fi network."
        case .found:
            "Tap a server to fill in its hostname, port and HTTPS setting."
        case .failed(let message):
            message
        }
    }

    private func select(_ server: BonjourDiscoveryService.DiscoveredServer) {
        store.config.host = server.host
        store.config.port = server.port
        store.config.useTLS = server.useTLS
        store.resetConnectionState()
        HapticFeedback.selectionChanged()
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 13) {
                Image(systemName: connectionSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(connectionColor, in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(connectionTitle)
                        .font(.headline)
                    Text(connectionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()
            }

            Button {
                Task { await store.testConnection() }
            } label: {
                HStack {
                    if store.connectionState == .connecting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "wave.3.right")
                    }

                    Text(store.connectionState == .connecting ? "Connecting…" : "Test Connection")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(store.connectionState == .connecting)

            if case .failed(let message) = store.connectionState {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(connectionColor.opacity(0.18), lineWidth: 0.8)
        }
    }

    private var authenticationFootnote: String {
        store.config.useTLS
            ? "The password is stored in the iOS Keychain and protected in transit by TLS."
            : "The password is stored in the iOS Keychain. HTTP should only be used on a trusted private network."
    }

    private var fieldDivider: some View {
        Divider()
            .padding(.leading, 34)
    }

    private var connectionTitle: String {
        switch store.connectionState {
        case .idle: "Connection not tested"
        case .connecting: "Connecting to Mac mini"
        case .connected: "Server connected"
        case .failed: "Connection failed"
        }
    }

    private var connectionSubtitle: String {
        switch store.connectionState {
        case .idle:
            "Verify the address and credentials before starting a large transfer."
        case .connecting:
            "Checking the local server and available drive space."
        case .connected(let message):
            message
        case .failed:
            "Review the server address, firewall and credentials."
        }
    }

    private var connectionSymbol: String {
        switch store.connectionState {
        case .idle: "externaldrive"
        case .connecting: "network"
        case .connected: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    private var connectionColor: Color {
        switch store.connectionState {
        case .idle: .secondary
        case .connecting: .blue
        case .connected: .green
        case .failed: .red
        }
    }

    private func saveAndDismiss() {
        do {
            try store.save()
            didSave = true
            saveMessage = "Settings saved."
            dismiss()
        } catch {
            saveMessage = error.localizedDescription
            HapticFeedback.criticalError()
        }
    }

    private func restoreOriginalValues() {
        if let originalConfig {
            store.config = originalConfig
        }
        if let originalPassword {
            store.password = originalPassword
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                content
            }
            .padding(14)
            .background(
                Color(uiColor: .tertiarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.055), lineWidth: 0.5)
        }
    }
}

private struct SettingsField<Field: View>: View {
    let title: String
    let systemImage: String
    let field: Field

    init(
        title: String,
        systemImage: String,
        @ViewBuilder field: () -> Field
    ) {
        self.title = title
        self.systemImage = systemImage
        self.field = field()
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: systemImage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                field
                    .font(.body)
            }
        }
    }
}
