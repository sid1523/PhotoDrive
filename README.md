# PhotoDrive

A local-first iOS application for selecting photos and videos on an iPhone and transferring them directly over Wi-Fi to an external drive connected to a Mac mini.

> **v5 changes (server v1.2.0):** Fixed a bug where a server crash between creating a `.part` file and writing its metadata could permanently wedge that upload ID on the next attempt (`FileExistsError` → 500). The server now treats an orphaned `.part` file with no matching metadata as safe to discard and starts fresh. Also replaced the server's hardcoded 70 MB request-size cap with a constant derived from the client's documented 64 MB chunk-size ceiling plus headroom, so the two stay in sync if the max chunk size ever changes.

PhotoDrive consists of two parts:

1. **PhotoDrive for iOS** — a SwiftUI app that presents Apple’s system photo picker, previews the selected media, and uploads files with progress, retry, and resume support.
2. **PhotoSink for macOS** — a small Python server that receives resumable uploads and writes completed files to a configured folder on the external drive.

The app does **not** upload media to a cloud service. The iPhone communicates directly with the Mac mini on the local network.

---

## Contents

1. [What the project does](#what-the-project-does)
2. [How the system works](#how-the-system-works)
3. [Why the app uses a local API instead of SMB](#why-the-app-uses-a-local-api-instead-of-smb)
4. [Project structure](#project-structure)
5. [Requirements](#requirements)
6. [Quick-start installation](#quick-start-installation)
7. [Detailed Mac mini setup](#detailed-mac-mini-setup)
8. [Running PhotoSink automatically with launchd](#running-photosink-automatically-with-launchd)
9. [Detailed Xcode and iOS setup](#detailed-xcode-and-ios-setup)
10. [Configuring the app](#configuring-the-app)
11. [Bonjour discovery](#bonjour-discovery)
12. [TLS and HTTPS](#tls-and-https)
13. [How resumable uploads work](#how-resumable-uploads-work)
14. [Server filesystem layout](#server-filesystem-layout)
15. [User interface behavior](#user-interface-behavior)
16. [Performance and storage guidance](#performance-and-storage-guidance)
17. [Security model](#security-model)
18. [SMB sharing](#smb-sharing)
19. [Troubleshooting](#troubleshooting)
20. [Maintenance and recovery](#maintenance-and-recovery)
21. [Current limitations](#current-limitations)
22. [Recommended production hardening](#recommended-production-hardening)
23. [Uninstalling](#uninstalling)
24. [Final setup checklist](#final-setup-checklist)

---

## What the project does

PhotoDrive lets you:

- Open Apple’s native photo picker.
- Select multiple images and videos.
- Preserve the file representation provided by the system picker.
- Review the selected media in a square Apple Photos-style grid.
- See video durations and RAW/HEIC format badges.
- Remove individual items before uploading.
- Transfer one or two files at a time.
- Track total bytes, completed items, speed, and estimated remaining time.
- Continue the rest of the queue when one item fails.
- Retry failed items without restarting already received bytes when the server still has the partial upload.
- Store completed files in a folder on an external drive attached to the Mac mini.

The Mac server also:

- Requires a username and password.
- Restricts uploads to a configured root directory.
- Stores incomplete files separately from completed files.
- Confirms the accepted byte offset after every chunk.
- Renames a file into its final destination only after the full declared size has arrived.
- Avoids overwriting existing files by adding ` (1)`, ` (2)`, and so on.
- Optionally advertises itself over Bonjour as `_photosink._tcp`.
- Optionally serves the same API over HTTPS.

---

## How the system works

At a high level:

```text
┌───────────────────────────┐
│ iPhone                    │
│                           │
│ PHPickerViewController    │
│          │                │
│          ▼                │
│ App temporary file        │
│          │                │
│          ▼                │
│ ResumableUploadService    │
└──────────┬────────────────┘
           │ Wi-Fi / HTTP(S)
           ▼
┌───────────────────────────┐
│ Mac mini                  │
│                           │
│ PhotoSink Python server   │
│          │                │
│          ▼                │
│ .photosink/incoming/*.part│
│          │                │
│          ▼ atomic rename  │
│ External drive folder     │
└───────────────────────────┘
```

The detailed flow is:

1. `PHPickerViewController` returns a set of `PHPickerResult` objects.
2. Each result exposes an `NSItemProvider` file representation.
3. `PhotoPickerViewModel` immediately copies that temporary representation into an app-owned temporary file. This copy must happen before the provider callback returns.
4. The app reads the file size and creates a thumbnail. It does not load the entire media file into RAM.
5. `TransferManager` creates an upload queue with a concurrency limit of one or two files.
6. `ResumableUploadService` stages a bounded chunk from the source file and uploads that chunk with `URLSessionUploadTask`.
7. The Mac server appends the chunk to a hidden `.part` file and responds with the next accepted offset.
8. If the connection drops, the client starts the same upload again using the item’s stable UUID. The server reports the existing offset, allowing the client to continue from that position.
9. When all declared bytes have arrived, the server atomically renames the partial file into the requested destination.

### Memory behavior

The implementation is designed to avoid out-of-memory crashes:

- The full photo or video is never converted into one large Swift `Data` value.
- Source files are read through `FileHandle`.
- Chunk staging uses a 256 KB copy buffer.
- Upload request bodies are file-backed.
- At most two file uploads are active.

### Device-storage behavior

RAM usage is bounded, but the selected media is copied into the app’s temporary directory before upload. Therefore, the iPhone needs enough **free storage**, not just enough memory.

Approximate temporary storage requirement:

```text
Total size of all selected media
+ up to 2 × configured chunk size
+ thumbnail and filesystem overhead
```

For example, selecting 20 GB of videos can temporarily require approximately 20 GB of free iPhone storage. For very large libraries, transfer in smaller batches.

---

## Why the app uses a local API instead of SMB

The external-drive folder can still be shared through SMB for Finder access, but the iOS app does not write through SMB.

A purpose-built local API is used because it gives the application explicit control over:

- Confirmed byte offsets.
- Resuming after connection loss.
- Bounded-memory streaming.
- Per-file progress.
- Retry behavior.
- Atomic finalization.
- Duplicate filename handling.
- Authentication errors.
- Server health and free-space reporting.

A direct SMB client would require a separate SMB library and would make upload progress, retry semantics, and stream behavior dependent on that library’s implementation. The local API keeps the transfer contract small and predictable.

---

## Project structure

```text
PhotoDriveArchitecture-v4/
├── README.md
├── MacServer/
│   ├── photosink_server.py
│   ├── requirements.txt
│   ├── com.example.photosink.plist
│   ├── register_bonjour.sh
│   └── TLS_CONFIGURATION.md
└── PhotoDrive/
    ├── App/
    │   └── PhotoDriveApp.swift
    ├── Models/
    │   ├── NetworkConfig.swift
    │   └── SelectedMedia.swift
    ├── Resources/
    │   ├── Info.plist.fragment.xml
    │   └── PrivacyInfo.xcprivacy
    ├── Services/
    │   ├── BonjourDiscoveryService.swift
    │   ├── HapticFeedback.swift
    │   ├── KeychainStore.swift
    │   ├── LocalNetworkPermissionPrompter.swift
    │   ├── NetworkConfigStore.swift
    │   └── ResumableUploadService.swift
    ├── ViewModels/
    │   ├── PhotoPickerViewModel.swift
    │   └── TransferManager.swift
    └── Views/
        ├── FloatingTransferCard.swift
        ├── MainDashboard.swift
        ├── PhotoGridView.swift
        ├── PhotoPickerView.swift
        └── SettingsView.swift
```

### Main iOS files

| File | Responsibility |
|---|---|
| `PhotoDriveApp.swift` | Creates the shared configuration, picker, and transfer objects. |
| `NetworkConfig.swift` | Holds host, port, destination, TLS, chunk-size, and concurrency settings. |
| `SelectedMedia.swift` | Represents an imported image or video and its display metadata. |
| `PhotoPickerViewModel.swift` | Materializes picker results into app-owned temporary files. |
| `TransferManager.swift` | Runs the queue and exposes batch/item progress and failure state. |
| `ResumableUploadService.swift` | Implements the HTTP API, chunk staging, retries, and progress callbacks. |
| `BonjourDiscoveryService.swift` | Searches for `_photosink._tcp` services on the local network. |
| `NetworkConfigStore.swift` | Saves non-secret settings and performs connection tests. |
| `KeychainStore.swift` | Stores the server password in the iOS Keychain. |
| `MainDashboard.swift` | Main photo-selection and upload screen. |
| `PhotoGridView.swift` | Apple Photos-style square media grid. |
| `FloatingTransferCard.swift` | Batch progress, speed, byte count, and ETA display. |
| `SettingsView.swift` | Server discovery, manual configuration, and connection testing. |

### Main server files

| File | Responsibility |
|---|---|
| `photosink_server.py` | Authenticated resumable upload API and optional Bonjour publication. |
| `requirements.txt` | Python dependency list. |
| `com.example.photosink.plist` | Example per-user LaunchAgent. |
| `register_bonjour.sh` | Manual Bonjour diagnostic fallback. Usually not required. |
| `TLS_CONFIGURATION.md` | Certificate and hostname guidance. |

---

## Requirements

### iPhone and iOS project

- iPhone running iOS 17 or later.
- Xcode 15 or later.
- A real iPhone for final local-network and haptic testing.
- The iPhone connected to the same reachable local network as the Mac mini.

The simulator can compile and display much of the interface, but it is not a reliable substitute for testing:

- Local-network privacy prompts.
- Bonjour discovery on the actual LAN.
- Photo-library picker behavior with a real library.
- Haptic feedback.
- Long uploads while the device locks or the app changes state.

### Mac mini

- macOS.
- Python 3.10 or later recommended.
- The external drive mounted and writable by the account running PhotoSink.
- Local network access between the iPhone and Mac mini.
- `aiohttp`, installed from `requirements.txt`.

### Network

- Both devices must be on a network that permits device-to-device communication.
- Guest Wi-Fi, access-point isolation, some corporate VLANs, and some mesh configurations can block local peer traffic or multicast DNS.
- For reliable manual addressing, reserve the Mac mini’s IP address in the router or use its `.local` hostname.

---

## Quick-start installation

This section gets the system running over HTTP on a trusted private network. Read [TLS and HTTPS](#tls-and-https) before using PhotoDrive on an untrusted network or for sensitive media.

### Part 1: Prepare the external drive

Assume the drive is mounted as:

```text
/Volumes/PhotoArchive
```

Create the root folder used by PhotoSink:

```bash
mkdir -p "/Volumes/PhotoArchive/iPhone Uploads"
```

Confirm that your current Mac account can write to it:

```bash
touch "/Volumes/PhotoArchive/iPhone Uploads/.photosink-write-test"
rm "/Volumes/PhotoArchive/iPhone Uploads/.photosink-write-test"
```

If this fails, fix the drive ownership, permissions, mount state, or filesystem before continuing.

### Part 2: Install and run the server manually

Copy the `MacServer` files into a permanent directory:

```bash
mkdir -p "$HOME/PhotoSink"
cp MacServer/photosink_server.py "$HOME/PhotoSink/"
cp MacServer/requirements.txt "$HOME/PhotoSink/"
cd "$HOME/PhotoSink"
```

Create a virtual environment and install dependencies:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
```

Generate a password and save it somewhere secure:

```bash
export PHOTOSINK_PASSWORD="$(openssl rand -base64 32)"
printf 'PhotoSink password: %s\n' "$PHOTOSINK_PASSWORD"
```

Set the server configuration:

```bash
export PHOTOSINK_ROOT="/Volumes/PhotoArchive/iPhone Uploads"
export PHOTOSINK_USERNAME="photosink"
export PHOTOSINK_PORT="8787"
export PHOTOSINK_BONJOUR_ENABLED="1"
export PHOTOSINK_BONJOUR_NAME="PhotoSink on Mac mini"
```

Start the server:

```bash
python photosink_server.py
```

Keep this Terminal window open during the first test.

### Part 3: Test the server on the Mac

Open another Terminal window and run:

```bash
curl --fail \
  --user "photosink:YOUR_PASSWORD" \
  http://127.0.0.1:8787/v1/health
```

Replace `YOUR_PASSWORD` with the generated password.

A successful response resembles:

```json
{
  "status": "ok",
  "version": "1.2.0",
  "free_bytes": 9876543210
}
```

`free_bytes` is the available space on the filesystem containing `PHOTOSINK_ROOT`.

### Part 4: Build the iOS app

1. Open Xcode.
2. Create a new **iOS App** project named `PhotoDrive`.
3. Select **SwiftUI** for the interface and **Swift** for the language.
4. Set the deployment target to iOS 17.0 or later.
5. Delete or exclude Xcode’s generated app/root-view files if they conflict with the supplied files.
6. Drag the entire `PhotoDrive/` folder from this package into the Xcode project navigator.
7. Select **Copy items if needed**.
8. Ensure all Swift files and both resource files are members of the application target.
9. Merge the keys from `Resources/Info.plist.fragment.xml` into the target’s Info configuration.
10. Build and run on a real iPhone.

### Part 5: Connect the app

On the iPhone:

1. Open PhotoDrive.
2. Open **Server Settings**.
3. Allow local-network access when iOS asks.
4. Use **Find Nearby Servers** and select the Mac mini, or enter the connection manually.
5. Enter the server username and password.
6. Enter a destination path relative to the configured server root, for example `2026/July`.
7. Tap **Test Connection**.
8. Save the settings.
9. Return to the dashboard, select media, and tap **Upload**.

If `PHOTOSINK_ROOT` is:

```text
/Volumes/PhotoArchive/iPhone Uploads
```

and the app destination is:

```text
2026/July
```

then completed media is stored under:

```text
/Volumes/PhotoArchive/iPhone Uploads/2026/July
```

Do not enter the full Mac filesystem path in the iOS destination field. It is intentionally a relative path beneath `PHOTOSINK_ROOT`.

---

## Detailed Mac mini setup

### 1. Choose a stable external-drive mount name

The LaunchAgent and server configuration refer to the drive by path. If the volume name changes, the configured path no longer points to the intended drive.

Recommended:

- Give the drive a permanent, simple name such as `PhotoArchive`.
- Keep the target root at a stable path such as `/Volumes/PhotoArchive/iPhone Uploads`.
- Do not run the service when the external drive is absent unless you intentionally want macOS to create a similarly named folder on the internal disk.

Before starting PhotoSink, verify the drive:

```bash
ls -ld "/Volumes/PhotoArchive"
ls -ld "/Volumes/PhotoArchive/iPhone Uploads"
```

### 2. Install Python

Check the installed version:

```bash
python3 --version
```

Python 3.10 or later is recommended. The project uses modern type annotations and asynchronous I/O.

### 3. Install PhotoSink

Recommended layout:

```text
/Users/YOUR_USER/PhotoSink/
├── .venv/
├── photosink_server.py
├── requirements.txt
└── tls/                  # only when HTTPS is configured
```

Installation:

```bash
mkdir -p "$HOME/PhotoSink"
cp MacServer/photosink_server.py "$HOME/PhotoSink/"
cp MacServer/requirements.txt "$HOME/PhotoSink/"
cd "$HOME/PhotoSink"

python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
```

### 4. Understand the environment variables

| Variable | Required | Default | Meaning |
|---|---:|---|---|
| `PHOTOSINK_ROOT` | Recommended | `/Volumes/PhotoArchive/iPhone Uploads` | Absolute server-side root under which all client destination paths are resolved. |
| `PHOTOSINK_USERNAME` | No | `photosink` | HTTP Basic authentication username. |
| `PHOTOSINK_PASSWORD` | **Yes** | Empty | Authentication password. The server refuses to start when this is empty. |
| `PHOTOSINK_HOST` | No | `0.0.0.0` | Listen address. `0.0.0.0` accepts connections on available interfaces. |
| `PHOTOSINK_PORT` | No | `8787` | TCP port used by HTTP or HTTPS. |
| `PHOTOSINK_BONJOUR_ENABLED` | No | `1` | Enables automatic `_photosink._tcp` advertisement. Set `0` to disable it. |
| `PHOTOSINK_BONJOUR_NAME` | No | `PhotoSink on Mac mini` | Friendly name shown in the iOS Nearby Servers section. |
| `PHOTOSINK_PUBLIC_HOST` | No | Empty | Hostname advertised to the iOS app, primarily for TLS certificate matching. |
| `PHOTOSINK_TLS_CERT` | No | Empty | Path to the PEM certificate/full chain. Must be paired with `PHOTOSINK_TLS_KEY`. |
| `PHOTOSINK_TLS_KEY` | No | Empty | Path to the matching unencrypted private key. Must be paired with `PHOTOSINK_TLS_CERT`. |

### 5. Run in the foreground first

Do not install the LaunchAgent until manual operation succeeds.

```bash
cd "$HOME/PhotoSink"
source .venv/bin/activate

export PHOTOSINK_ROOT="/Volumes/PhotoArchive/iPhone Uploads"
export PHOTOSINK_USERNAME="photosink"
export PHOTOSINK_PASSWORD="YOUR_LONG_RANDOM_PASSWORD"
export PHOTOSINK_PORT="8787"
export PHOTOSINK_BONJOUR_ENABLED="1"
export PHOTOSINK_BONJOUR_NAME="PhotoSink on Mac mini"

python photosink_server.py
```

Expected startup information includes the HTTP listener and, when enabled, a Bonjour message similar to:

```text
Bonjour: PhotoSink on Mac mini._photosink._tcp.local. on port 8787 (HTTP)
```

### 6. macOS Firewall

The first launch may cause macOS to ask whether Python can accept incoming connections. Allow incoming connections for the Python executable used by the virtual environment.

The relevant executable is normally:

```text
/Users/YOUR_USER/PhotoSink/.venv/bin/python
```

If the health endpoint works on the Mac but the iPhone cannot connect, firewall configuration is one of the first items to check.

### 7. Mac sleep behavior

A sleeping Mac may interrupt uploads. For reliable operation:

- Keep the Mac mini awake during large transfers.
- Configure appropriate Energy settings.
- Enable network wake where suitable.
- Keep the external drive mounted and powered.

The application can resume a partial file after an ordinary network drop, but it cannot communicate with a Mac that remains asleep or whose external drive is unavailable.

---

## Running PhotoSink automatically with launchd

The package includes `MacServer/com.example.photosink.plist`, an example **per-user LaunchAgent**.

A per-user LaunchAgent starts after that user logs in. It is suitable for a Mac mini that normally remains logged in. A server that must be available before login requires a properly secured LaunchDaemon instead.

### 1. Copy the server files to their final location

The template assumes:

```text
/Users/YOUR_USER/PhotoSink/.venv/bin/python
/Users/YOUR_USER/PhotoSink/photosink_server.py
```

### 2. Edit the plist

Copy it to a temporary location and replace all placeholders:

```bash
cp MacServer/com.example.photosink.plist /tmp/com.example.photosink.plist
open -e /tmp/com.example.photosink.plist
```

At minimum, update:

- Every `YOUR_USER` value.
- `PHOTOSINK_ROOT`.
- `PHOTOSINK_PASSWORD`.
- The Python executable path if your installation differs.
- The server script path if your installation differs.

The password is stored as plaintext inside this sample plist. Protect the file:

```bash
chmod 600 /tmp/com.example.photosink.plist
```

Do not commit the edited plist containing a real password to source control.

### 3. Validate the plist

```bash
plutil -lint /tmp/com.example.photosink.plist
```

Expected result:

```text
/tmp/com.example.photosink.plist: OK
```

### 4. Install the LaunchAgent

```bash
mkdir -p "$HOME/Library/LaunchAgents"
cp /tmp/com.example.photosink.plist \
  "$HOME/Library/LaunchAgents/com.example.photosink.plist"
chmod 600 "$HOME/Library/LaunchAgents/com.example.photosink.plist"
```

### 5. Load or reload it

```bash
launchctl bootout "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.example.photosink.plist" \
  2>/dev/null || true

launchctl bootstrap "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.example.photosink.plist"
```

### 6. Check service status

```bash
launchctl print "gui/$(id -u)/com.example.photosink"
```

### 7. Read the logs

The sample plist writes logs to:

```text
~/Library/Logs/photosink.log
~/Library/Logs/photosink-error.log
```

Watch them live:

```bash
tail -f "$HOME/Library/Logs/photosink.log" \
        "$HOME/Library/Logs/photosink-error.log"
```

### 8. Stop the LaunchAgent

```bash
launchctl bootout "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.example.photosink.plist"
```

### LaunchAgent and external-drive timing

A LaunchAgent may start before the external drive is ready after login. The current server creates `PHOTOSINK_ROOT` when starting. To avoid accidentally creating the root path on the internal disk when the expected volume is not mounted:

- Ensure the drive mounts consistently before the agent starts.
- Consider a wrapper script that verifies `/Volumes/PhotoArchive` exists before launching Python.
- For a hardened deployment, make missing-volume detection a fatal startup condition.

---

## Detailed Xcode and iOS setup

### 1. Create the project

In Xcode:

1. Choose **File → New → Project**.
2. Select **iOS → App**.
3. Product name: `PhotoDrive`.
4. Interface: **SwiftUI**.
5. Language: **Swift**.
6. Choose your development team and bundle identifier.

Set the deployment target to iOS 17.0 or later.

### 2. Add the supplied source files

Drag the `PhotoDrive` directory from this package into the Xcode project.

In the import dialog:

- Enable **Copy items if needed**.
- Add files to the PhotoDrive application target.
- Use groups rather than folder references unless you intentionally prefer synchronized folders.

Avoid duplicate app entry points. The project must contain only one type marked with `@main`. Use the supplied `PhotoDriveApp.swift` and remove or exclude Xcode’s generated app file if necessary.

### 3. Add the privacy and Info.plist configuration

Merge the following keys from `Info.plist.fragment.xml` into the application target:

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>PhotoDrive connects to your Mac mini on your Wi-Fi network to transfer the photos and videos you select.</string>

<key>NSBonjourServices</key>
<array>
    <string>_photosink._tcp</string>
</array>

<key>NSAppTransportSecurity</key>
<dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
</dict>
```

These entries provide:

- A user-facing explanation for local-network access.
- Permission for browsing the `_photosink._tcp` Bonjour service type.
- Development-time support for HTTP connections to local hosts.

Add `PrivacyInfo.xcprivacy` to the app target. The supplied manifest declares the project’s app-private `UserDefaults` use.

### 4. Photo-library permission behavior

This implementation uses `PHPickerViewController` and item providers. It does not request general PhotoKit library access.

Therefore, this implementation does not require `NSPhotoLibraryUsageDescription` solely for selecting media through PHPicker.

Add the following key only if future code directly requests `PHPhotoLibrary` authorization or queries `PHAsset` outside the picker:

```xml
<key>NSPhotoLibraryUsageDescription</key>
<string>PhotoDrive accesses your photo library to read metadata for the photos and videos you choose to transfer.</string>
```

The app does not write into the Photos library, so `NSPhotoLibraryAddUsageDescription` is not required by the current implementation.

### 5. Frameworks and modules

The source uses system modules including:

- SwiftUI
- UIKit
- PhotosUI
- AVFoundation
- QuickLookThumbnailing
- Network
- Security
- UniformTypeIdentifiers

Xcode normally links the required system frameworks automatically through the imports. If your target reports a missing-link error, add the corresponding Apple system framework in **Frameworks, Libraries, and Embedded Content**.

### 6. Build settings

Recommended:

- iOS deployment target: 17.0+
- Swift language mode: the Xcode default for the project
- Supported interface orientations: your product choice
- App Transport Security: use the supplied local-network exception for HTTP development; review it when enforcing HTTPS

### 7. Run on a physical iPhone

1. Connect the iPhone to Xcode.
2. Select the device as the run destination.
3. Sign and run the app.
4. Open Server Settings.
5. Start nearby-server discovery or test a manually entered host.
6. Accept the local-network access prompt.

If local-network access was previously denied, re-enable it for PhotoDrive in the iOS Settings app.

---

## Configuring the app

The settings screen supports both Bonjour discovery and manual entry.

### Use HTTPS

- Off: the app uses `http://`.
- On: the app uses `https://` and normal iOS certificate/hostname validation.

Do not turn this on until the Mac server has a trusted certificate configured.

### Host

Examples:

```text
mac-mini.local
192.168.1.20
photos.example.net
```

Use:

- A `.local` name or LAN IP for trusted-LAN HTTP testing.
- The exact certificate hostname for HTTPS.

Do not include `http://`, `https://`, a path, or a trailing slash. The app constructs the URL from the scheme, host, and port fields.

### Port

Default:

```text
8787
```

The app and server must use the same port.

### Destination folder

This is a **relative path beneath `PHOTOSINK_ROOT`**.

Examples:

```text
2026/July
Family/iPhone 15 Pro
Incoming
```

Do not enter:

```text
/Volumes/PhotoArchive/iPhone Uploads/2026/July
```

The server removes a leading slash and verifies that the resolved destination cannot escape the configured root.

### Username and password

Defaults:

```text
Username: photosink
Password: no default; you must set one on the server
```

The username and non-secret configuration are stored using app-private preferences. The password is stored in the iOS Keychain with device-only accessibility.

### Chunk size

Allowed range:

```text
4 MB to 64 MB
```

Default:

```text
16 MB
```

Smaller chunks:

- Resume with less retransmission after a dropped chunk.
- Create more requests and filesystem synchronization operations.

Larger chunks:

- Reduce request overhead.
- Temporarily consume more iPhone storage per active upload.
- May retransmit more data when a request fails before the server confirms it.

For most home LANs, 16 MB is a reasonable starting value.

### Concurrent uploads

Allowed values:

```text
1 or 2
```

Use one when:

- The external drive is slow.
- Wi-Fi is unstable.
- You want the simplest speed/ETA behavior.
- You are transferring very large videos.

Use two when:

- The Mac, drive, and Wi-Fi can handle parallel writes.
- You are transferring many mixed-size files.

### Test Connection

Connection testing calls:

```text
GET /v1/health
```

A successful response confirms:

- The host and port are reachable.
- The HTTP/HTTPS choice is correct.
- TLS validation succeeds when enabled.
- The username and password are accepted.
- The configured server root is accessible enough to report disk usage.

The settings screen also displays the free space returned by the server.

---

## Bonjour discovery

Bonjour is optional. Manual host entry always remains available.

### What the server advertises

When `PHOTOSINK_BONJOUR_ENABLED=1`, the Python process starts macOS’s built-in `/usr/bin/dns-sd` and advertises:

```text
_photosink._tcp.local.
```

Default friendly name:

```text
PhotoSink on Mac mini
```

The advertisement includes non-secret TXT metadata:

```text
version=1.2.0
api=/v1
scheme=http or https
tls=0 or 1
hostname=<PHOTOSINK_PUBLIC_HOST, when configured>
```

It does not advertise:

- Username.
- Password.
- External-drive paths.
- Media filenames.

### How the iOS app uses it

`BonjourDiscoveryService`:

1. Searches for `_photosink._tcp.` in `local.`.
2. Resolves discovered services.
3. Reads the service hostname and port.
4. Reads the `tls` flag.
5. Uses the advertised `hostname` value when `PHOTOSINK_PUBLIC_HOST` is present.
6. Lets the user apply the result to the settings fields.

The user still enters credentials separately.

### Why `PHOTOSINK_PUBLIC_HOST` matters for HTTPS

Suppose Bonjour resolves the Mac as:

```text
mac-mini.local
```

but the TLS certificate is valid only for:

```text
photos.example.net
```

Set:

```bash
export PHOTOSINK_PUBLIC_HOST="photos.example.net"
```

The app will then use the certificate-compatible hostname instead of the mDNS hostname.

That hostname must resolve to the Mac mini’s private IP from the iPhone’s network.

### Disable automatic advertisement

```bash
export PHOTOSINK_BONJOUR_ENABLED="0"
```

The upload API continues working. Enter the server manually in the app.

### Manual diagnostic advertisement

`register_bonjour.sh` is a diagnostic fallback. The Python server already advertises automatically by default, so you normally do not run this script.

To test Bonjour separately:

```bash
cd MacServer
chmod +x register_bonjour.sh
./register_bonjour.sh
```

Stop it with `Control-C`.

### When discovery fails but manual connection works

This usually means multicast DNS is blocked while ordinary unicast traffic is permitted. Common causes include:

- Guest Wi-Fi isolation.
- VLAN boundaries.
- Router multicast filtering.
- VPN routing.
- Corporate network policy.

Use the Mac’s reserved IP or hostname manually, or adjust the network configuration.

---

## TLS and HTTPS

### Important HTTP warning

The default sample configuration uses HTTP for quick operation on a trusted private LAN.

With HTTP:

- HTTP Basic credentials are not encrypted.
- Photo and video bytes are not encrypted.
- Anyone able to observe that network path may be able to read the credentials and transferred content.

Use HTTPS for sensitive libraries, shared networks, workplaces, or any network you do not fully trust.

### The iOS app does not bypass trust checks

When HTTPS is enabled, the app uses normal `URLSession` server-trust and hostname validation.

The project intentionally does not:

- Accept every certificate.
- Ignore an expired certificate.
- Ignore a hostname mismatch.
- Disable certificate-chain validation.
- Add an insecure trust delegate.

### Required server files

PhotoSink expects:

- A PEM certificate file containing the leaf certificate and required intermediate certificates.
- The matching unencrypted private key in PEM format.

Example paths:

```text
/Users/YOUR_USER/PhotoSink/tls/server-fullchain.pem
/Users/YOUR_USER/PhotoSink/tls/server-key.pem
```

Protect the private key:

```bash
chmod 600 "$HOME/PhotoSink/tls/server-key.pem"
```

### Configure HTTPS

```bash
export PHOTOSINK_TLS_CERT="$HOME/PhotoSink/tls/server-fullchain.pem"
export PHOTOSINK_TLS_KEY="$HOME/PhotoSink/tls/server-key.pem"
export PHOTOSINK_PUBLIC_HOST="photos.example.net"
```

Both certificate and key variables must be set. Setting only one causes startup failure.

Then start PhotoSink normally:

```bash
python photosink_server.py
```

The same port now serves HTTPS instead of HTTP.

### Certificate hostname rule

The hostname used by the iOS app must be covered by the certificate Subject Alternative Name.

A certificate for:

```text
photos.example.net
```

will not validate when the app connects to:

```text
192.168.1.20
mac-mini.local
```

unless those identifiers are also validly included in the certificate.

### Recommended certificate approaches

#### Option A: Publicly trusted certificate with private DNS

1. Use a real domain you control, such as `photos.example.net`.
2. Obtain a publicly trusted certificate for that hostname.
3. Make the hostname resolve to the Mac mini’s private IP only on your local network.
4. Set `PHOTOSINK_PUBLIC_HOST` to that hostname.

This avoids installing a private CA on every iPhone.

#### Option B: Private certificate authority

1. Create or use an internal CA.
2. Issue a server certificate for a stable private hostname.
3. Install the CA root certificate on the iPhone.
4. Explicitly trust or manage the CA according to your device-management policy.
5. Keep the server private key only on the Mac mini.

### Test HTTPS from another device

```bash
curl --fail \
  --user "photosink:YOUR_PASSWORD" \
  https://photos.example.net:8787/v1/health
```

Do not treat `curl -k` as a successful production test. It disables certificate verification and can hide the same problem that the iOS app will correctly reject.

### Configure the iOS app

1. Turn on **Use HTTPS**.
2. Use the exact certificate hostname.
3. Keep the configured port aligned with the server.
4. Tap **Test Connection**.

### ATS after HTTPS migration

The supplied `NSAllowsLocalNetworking` exception supports local HTTP development. After the deployment is fully HTTPS and the app makes no HTTP local requests, review whether the exception is still necessary for your final product configuration.

See `MacServer/TLS_CONFIGURATION.md` for a focused TLS reference.

---

## How resumable uploads work

Each selected media item receives a stable UUID for the current app session. That UUID becomes the server upload ID.

### 1. Start or resume

The client sends:

```http
POST /v1/uploads
Authorization: Basic <credentials>
Content-Type: application/json
```

Example body:

```json
{
  "client_file_id": "50e626e3-9b93-4cff-a80a-b58c50f8b531",
  "filename": "IMG_1234.HEIC",
  "size": 4839211,
  "destination": "2026/July",
  "content_type": "image/heic"
}
```

For a new upload, the server returns an offset of `0`.

For an existing partial upload with the same UUID, filename, and size, it returns the current `.part` file size.

For an already completed upload, it reports completion and the stored filename.

### 2. Upload a chunk

The client sends:

```http
PUT /v1/uploads/<upload-id>/chunk
Authorization: Basic <credentials>
Content-Type: application/octet-stream
X-Upload-Offset: 16777216
X-Chunk-Length: 16777216
```

The body contains exactly the declared number of bytes.

The server verifies:

- The upload ID exists.
- The offset matches the current partial-file length.
- The chunk does not exceed the declared total file size.
- The body length matches `X-Chunk-Length`.

It writes the chunk, flushes it, calls `fsync`, and returns the next offset.

### 3. Offset mismatch recovery

If the client and server disagree, the server returns HTTP `409` with:

```json
{
  "error": "Offset mismatch",
  "expected_offset": 33554432
}
```

The client adopts the server-confirmed offset and continues.

This is useful when the server accepted a chunk but the response was lost during a network interruption.

### 4. Complete

After the confirmed offset equals the declared size, the client sends:

```http
POST /v1/uploads/<upload-id>/complete
```

The server verifies the partial file size and atomically renames it to the final path.

### 5. Retry behavior

Transient errors are retried up to five attempts per chunk with exponential backoff. The retryable conditions include common connection loss, timeout, DNS, and selected server-side errors.

A file that ultimately fails is marked visually, while other queued files continue. **Retry Failed** submits those files again and requests the server’s current offset.

### Important resume boundary

The current stable UUID lives in the in-memory selection/transfer model. Resume works for network interruption and retry while that queue remains available. The queue is not yet persisted across app termination or device restart.

---

## Server filesystem layout

Assume:

```text
PHOTOSINK_ROOT=/Volumes/PhotoArchive/iPhone Uploads
```

PhotoSink creates:

```text
/Volumes/PhotoArchive/iPhone Uploads/
├── .photosink/
│   ├── incoming/
│   │   └── <upload-uuid>.part
│   └── metadata/
│       └── <upload-uuid>.json
└── <client destination folders>/
    └── completed media files
```

### `.photosink/incoming`

Contains incomplete media bytes. A `.part` file is not presented as completed media.

### `.photosink/metadata`

Contains JSON records with information such as:

- Upload ID.
- Original filename.
- Declared size.
- Requested destination.
- Reserved final path.
- Content type.
- Upload state.

Completed metadata is retained so an immediate repeated request with the same upload ID is idempotent.

### Final filenames

If the requested destination already contains:

```text
IMG_1234.HEIC
```

PhotoSink chooses:

```text
IMG_1234 (1).HEIC
```

then:

```text
IMG_1234 (2).HEIC
```

and so on.

The server also reserves a final name when an upload starts, preventing concurrent partial uploads from selecting the same destination name.

### Path protection

The client supplies only a relative destination. The server resolves it beneath `PHOTOSINK_ROOT` and rejects destinations that would escape that root.

The final filename is reduced to a single basename, so a supplied filename cannot inject another directory path.

---

## User interface behavior

### Empty state

When no media is selected, the dashboard shows:

- A large secondary photo symbol.
- A short explanation.
- A prominent **Select Photos to Transfer** button.

### Photo selection

The app uses `PHPickerViewController` with:

- Multiple selection.
- Images and videos.
- Ordered selection behavior.
- Current asset representation preference.

The user selects media through Apple’s system interface. PhotoDrive receives only the chosen item representations.

### Media grid

Selected assets appear in an adaptive `LazyVGrid` with:

- Square thumbnails.
- 8-point continuous rounded corners.
- Compact spacing.
- Video icon and duration.
- RAW or HEIC badge when applicable.
- File-size badge.
- Inline deselection control.
- Per-file progress and state overlays.

### Transfer card

The floating progress card shows both item and byte progress, for example:

```text
Uploading 4 of 24 items…
1.2 GB of 4.8 GB • 45 MB/s • 2 mins remaining
```

The ETA is an estimate derived from remaining bytes and the current aggregate speed. It can fluctuate, especially at the start of a transfer or when changing between files.

### Haptics

The app plays:

- A light impact when a batch begins.
- Success feedback when all items finish successfully.
- Error feedback on the first critical transfer failure.
- Selection feedback for selected item-management actions.

Haptics should be tested on a physical iPhone.

### Dark mode

The interface uses semantic system backgrounds, labels, materials, and status colors. It adapts automatically to light and dark appearance.

---

## Performance and storage guidance

### Recommended starting configuration

```text
Chunk size: 16 MB
Concurrent uploads: 2
```

Use one concurrent upload when the drive or Wi-Fi is a bottleneck.

### What controls speed

Transfer speed can be limited by:

- iPhone Wi-Fi link quality.
- Router and access-point capacity.
- Mac mini network connection.
- External-drive write performance.
- Filesystem synchronization on every chunk.
- TLS overhead.
- Other network or disk activity.
- Media export behavior from the system picker.

### Temporary iPhone storage

The app copies every selected item into its temporary directory. Select batches that fit comfortably in the iPhone’s available storage.

Example:

```text
Selected media: 12 GB
Concurrency: 2
Chunk size: 16 MB
Approximate requirement: slightly more than 12.03 GB plus overhead
```

The main storage cost is the complete app-owned copies, not the chunk files.

### Temporary Mac storage

Partial files live on the same filesystem as `PHOTOSINK_ROOT`. The external drive must have room for:

- Incomplete `.part` files.
- Completed files.
- Metadata overhead.

A partial file is renamed rather than duplicated at completion, so completion does not normally require another full copy of the file.

### Choosing batch sizes

For a first real-world test:

1. Transfer a few small images.
2. Transfer one medium video.
3. Interrupt Wi-Fi during a larger video and use **Retry Failed**.
4. Confirm the final file opens on the Mac.
5. Increase batch size gradually.

---

## Security model

### Authentication

PhotoSink uses HTTP Basic authentication for every API endpoint.

The server compares username and password using constant-time comparisons.

### Credential storage

On iOS:

- Password: Keychain.
- Host, port, destination, username, TLS, chunk size, and concurrency: app-private preferences.

On the sample Mac LaunchAgent:

- Credentials are environment variables stored in the plist.
- The edited plist must be protected with restrictive file permissions.
- A hardened deployment should consider a stronger server-side secret-loading mechanism.

### Transport security

- HTTP: authenticated but unencrypted.
- HTTPS: encrypted and validated by the standard iOS trust system.

Authentication does not make HTTP confidential. Use HTTPS when network observation is a concern.

### Filesystem boundary

The server restricts requested destination paths to `PHOTOSINK_ROOT`. The iPhone cannot select an arbitrary absolute path elsewhere on the Mac through the API.

### Exposed network interface

The default `PHOTOSINK_HOST=0.0.0.0` listens on available interfaces. On a typical home network this allows LAN access, but it also means any routed network that can reach the Mac and port may attempt authentication.

Do not expose port `8787` directly to the public internet. Do not create a router port-forward for this sample service.

### Bonjour privacy

Bonjour exposes service availability and non-secret connection metadata on the local multicast domain. It does not expose credentials or media.

### Missing checksum validation

The current implementation validates declared byte counts and offsets but does not compute an end-to-end cryptographic checksum such as SHA-256. TCP/TLS and filesystem checks protect against many common corruption modes, but a production archival workflow should add a content hash and verify it before finalization.

---

## SMB sharing

You may enable macOS File Sharing for the same external-drive folder so it can be browsed from Finder or another computer.

SMB is independent of PhotoDrive:

```text
iPhone PhotoDrive app ── HTTP(S) API ──> PhotoSink
Finder / admin tools ─── SMB ──────────> shared folder
```

Recommended rules:

- Do not modify `.photosink/incoming` while uploads are active.
- Do not rename or delete an active `.part` file.
- Do not edit metadata JSON for an active upload.
- Treat `.photosink` as service state, not user media.
- Use SMB for browsing, organizing completed files, and administrative access.

The app transport remains the API because it provides its own resume and finalization guarantees.

---

## Troubleshooting

### The server refuses to start with `PHOTOSINK_PASSWORD must be set`

Set a non-empty password:

```bash
export PHOTOSINK_PASSWORD="YOUR_LONG_RANDOM_PASSWORD"
```

For launchd, add the value to the plist and reload the LaunchAgent.

### `python3` is not found

Install a supported Python 3 distribution, then update the LaunchAgent’s Python path to the actual interpreter inside the virtual environment.

Check:

```bash
which python3
python3 --version
```

### `ModuleNotFoundError: No module named 'aiohttp'`

Activate the virtual environment and install requirements:

```bash
cd "$HOME/PhotoSink"
source .venv/bin/activate
python -m pip install -r requirements.txt
```

### Health test returns `401 Unauthorized`

The username or password does not match the server configuration.

Check the exact values used by:

- The running shell, or
- `com.example.photosink.plist`.

Then reload the LaunchAgent after changes.

### Health test works on the Mac but not on the iPhone

Check:

1. The iPhone and Mac can reach one another.
2. The iPhone is not on guest Wi-Fi.
3. The Mac firewall permits the virtual-environment Python executable.
4. The server is listening on `0.0.0.0`, not only `127.0.0.1`.
5. The port matches the app.
6. A VPN is not routing or blocking local traffic.
7. Local-network permission is enabled for PhotoDrive.

From another computer on the same LAN, test:

```bash
curl --fail \
  --user "photosink:YOUR_PASSWORD" \
  http://MAC_LAN_IP:8787/v1/health
```

### Bonjour finds no server

Manual connection can still work.

Check:

- `PHOTOSINK_BONJOUR_ENABLED=1`.
- Server logs for the Bonjour startup message.
- `/usr/bin/dns-sd` exists.
- Both devices are on the same multicast domain.
- The network does not block mDNS.

Use the manual diagnostic script:

```bash
cd MacServer
./register_bonjour.sh
```

### Nearby server appears, but connection testing fails

Discovery proves only that the advertisement was visible. It does not prove:

- Credentials are correct.
- The server process is reachable through the firewall.
- HTTPS trust succeeds.
- The external root is healthy.

Read the error shown by **Test Connection** and check the Mac logs.

### HTTPS reports a certificate error

Typical causes:

- The certificate is not trusted by the iPhone.
- The certificate is expired.
- An intermediate certificate is missing.
- The app host does not match the certificate Subject Alternative Name.
- The app is connecting by IP while the certificate covers a DNS name.
- `PHOTOSINK_PUBLIC_HOST` is missing or incorrect.

Test without disabling verification:

```bash
curl --fail \
  --user "photosink:YOUR_PASSWORD" \
  https://YOUR_CERTIFICATE_HOST:8787/v1/health
```

### The LaunchAgent does not stay running

Validate and inspect:

```bash
plutil -lint "$HOME/Library/LaunchAgents/com.example.photosink.plist"
launchctl print "gui/$(id -u)/com.example.photosink"
cat "$HOME/Library/Logs/photosink-error.log"
```

Frequent causes:

- Incorrect Python path.
- Incorrect server-script path.
- Missing password.
- External drive not mounted.
- Certificate/key path incorrect.
- Permission failure writing to the external drive.
- `aiohttp` installed outside the LaunchAgent’s virtual environment.

### Files are written to the wrong folder

Remember:

```text
Actual destination = PHOTOSINK_ROOT + app destination
```

Do not repeat the root name in the app destination unless that extra folder is intentional.

### An uploaded filename has ` (1)` appended

A file with the original name already exists, or that name was reserved by another upload. This is expected collision protection.

### Upload stops when the app is backgrounded or the phone locks

The current queue uses a foreground `URLSession` design and is not a persisted background-transfer system. Keep the app active for long transfers. See [Current limitations](#current-limitations).

### The iPhone reports low storage during selection

The app creates temporary copies of selected media. Reduce the batch size or free device storage before selecting again.

### Retry starts from zero

Possible reasons:

- The server’s partial `.part` file was removed.
- The corresponding metadata file was removed.
- The app session was terminated and created a new item UUID after reselection.
- The filename or size no longer matches the stored upload metadata.
- The server root changed between attempts.

### The server reports an offset mismatch

The client handles valid `expected_offset` responses automatically. Repeated mismatches may indicate manual modification of `.photosink/incoming`, multiple incompatible clients using the same upload ID, or damaged metadata.

---

## Maintenance and recovery

### View current service state

```bash
find "/Volumes/PhotoArchive/iPhone Uploads/.photosink" -maxdepth 2 -type f -print
```

### Identify incomplete uploads

```bash
find "/Volumes/PhotoArchive/iPhone Uploads/.photosink/incoming" \
  -type f -name '*.part' -print
```

### Do not delete active state casually

Deleting a `.part` or its metadata prevents the corresponding retry from resuming correctly.

Before maintenance:

1. Stop the server.
2. Confirm no client is uploading.
3. Back up or inspect state.
4. Remove only records you intentionally want to abandon.

### Abandon a stale partial upload

The current sample does not include an administrative cleanup command. To remove a confirmed stale upload manually:

1. Stop PhotoSink.
2. Find the upload UUID shared by the `.part` and `.json` files.
3. Remove both files.
4. Restart PhotoSink.

Example:

```bash
rm "/Volumes/PhotoArchive/iPhone Uploads/.photosink/incoming/UUID.part"
rm "/Volumes/PhotoArchive/iPhone Uploads/.photosink/metadata/UUID.json"
```

Do this only when you are certain the upload should be discarded.

### Completed metadata retention

Completed metadata is intentionally retained for idempotent retries. Over time, these small JSON files accumulate.

A future maintenance tool can remove old completed metadata after a chosen retention period. Do not remove active-upload metadata.

### Backups

PhotoDrive is a transfer utility, not a backup policy by itself. For important media:

- Back up the external drive.
- Use more than one physical copy.
- Consider checksums and periodic integrity verification.
- Do not treat successful transfer as proof that the only original can be deleted without verification.

---

## Current limitations

The supplied implementation is a strong local-transfer foundation, but it has boundaries that should be understood before production use.

### 1. Foreground queue

The upload session is not configured as a fully persisted background `URLSession` workflow. iOS may suspend transfers after the app remains in the background or the device locks.

Keep PhotoDrive in the foreground for large transfers.

### 2. Queue is not persisted across app termination

Selected items, item UUIDs, and transfer records are held in memory. Force-quitting the app or rebooting the phone loses the active queue.

The server may retain partial bytes, but reselecting the same media creates new client item IDs, so automatic cross-launch resume is not yet implemented.

### 3. Temporary copies consume iPhone storage

Every selected item is copied into the app’s temporary directory before transfer. This avoids RAM pressure but can require substantial free storage.

### 4. No end-to-end cryptographic hash

The server verifies byte count and offset, not a client-provided SHA-256 digest.

### 5. Single configured user

The server supports one username/password pair through environment variables. It does not currently provide multiple users, roles, or per-destination permissions.

### 6. No remote administrative interface

There is no API for listing, cancelling, or cleaning server uploads. Maintenance is performed through the filesystem while the service is stopped.

### 7. No automatic media deletion

PhotoDrive does not delete originals from the iPhone after transfer. This is intentional for safety.

### 8. No cloud or internet relay

The design assumes direct local-network reachability. It does not provide NAT traversal, remote access, or a cloud relay.

### 9. Same-filesystem atomic rename assumption

The partial and final paths are both beneath `PHOTOSINK_ROOT`, so the rename is expected to occur on the same filesystem. Do not change the implementation to stage files on another volume without handling cross-filesystem finalization.

---

## Recommended production hardening

For a production or archival deployment, consider adding:

1. **HTTPS as the only transport**, with a trusted and renewable certificate.
2. **SHA-256 verification** before final rename.
3. **Persistent iOS queue storage**, including security-scoped or app-owned file references and stable upload IDs across launches.
4. **Background URLSession support** with a carefully designed whole-file or persisted-chunk strategy.
5. **Server-side free-space checks** before accepting an upload.
6. **Automatic stale-upload cleanup** with a configurable retention period.
7. **Structured server logging** and log rotation.
8. **Rate limiting and authentication lockout controls**.
9. **A better server secret source** than plaintext LaunchAgent environment values.
10. **Missing-volume startup protection** so the service fails closed when the external drive is absent.
11. **File-integrity reports** stored alongside completed batches.
12. **Automated integration tests** run against the iOS networking layer and server.
13. **Metrics and health monitoring** for available space, failed writes, and active uploads.
14. **Per-device or per-user credentials** if multiple iPhones will use the service.
15. **A signed and notarized macOS helper** if distributing beyond a private environment.

---

## Uninstalling

### Remove the iOS app

Delete PhotoDrive from the iPhone. Its sandbox, temporary files, app preferences, and Keychain item are then handled according to iOS application-data behavior.

### Stop and remove the LaunchAgent

```bash
launchctl bootout "gui/$(id -u)" \
  "$HOME/Library/LaunchAgents/com.example.photosink.plist" \
  2>/dev/null || true

rm -f "$HOME/Library/LaunchAgents/com.example.photosink.plist"
```

### Remove the server installation

```bash
rm -rf "$HOME/PhotoSink"
```

### Preserve or remove server state

Completed media is stored outside the application directory and is not removed by uninstalling the server.

The hidden state directory is:

```text
<PHOTOSINK_ROOT>/.photosink
```

Remove it only after confirming no incomplete transfer must be resumed and no retained metadata is needed:

```bash
rm -rf "/Volumes/PhotoArchive/iPhone Uploads/.photosink"
```

This command permanently removes partial uploads and metadata. It does not remove completed media outside `.photosink`.

---

## Final setup checklist

### Mac mini

- [ ] External drive has a stable volume name.
- [ ] `PHOTOSINK_ROOT` exists on the external drive.
- [ ] The service account can write to the root folder.
- [ ] Python virtual environment is created.
- [ ] `aiohttp` is installed from `requirements.txt`.
- [ ] A long random `PHOTOSINK_PASSWORD` is configured.
- [ ] Manual foreground server test succeeds.
- [ ] `/v1/health` succeeds locally.
- [ ] macOS Firewall permits the service Python executable.
- [ ] Bonjour is visible or a manual host is known.
- [ ] LaunchAgent is installed only after manual testing succeeds.
- [ ] External-drive mount timing has been considered.
- [ ] HTTPS is configured for sensitive use.

### Xcode project

- [ ] Deployment target is iOS 17 or later.
- [ ] All supplied Swift files are target members.
- [ ] Only one `@main` app type exists.
- [ ] `Info.plist` local-network keys are merged.
- [ ] `PrivacyInfo.xcprivacy` is included in the target.
- [ ] The app builds for a physical iPhone.

### iPhone app

- [ ] Local-network permission is allowed.
- [ ] Hostname/IP and port match the server.
- [ ] HTTP/HTTPS setting matches the server.
- [ ] TLS hostname matches the certificate when HTTPS is used.
- [ ] Username and password match the server.
- [ ] Destination is relative to `PHOTOSINK_ROOT`.
- [ ] **Test Connection** reports success and available space.
- [ ] A small image test completes.
- [ ] A video test completes and opens correctly on the Mac.
- [ ] A deliberate interrupted-transfer retry has been tested.

---

## Suggested first real transfer

Before transferring an entire library:

1. Select two ordinary photos and one short video.
2. Upload them into a test destination such as `PhotoDrive Test`.
3. Confirm all three files appear under the external-drive root.
4. Open each file on the Mac.
5. Compare the reported file sizes.
6. Repeat with a larger video.
7. Briefly disconnect Wi-Fi during the upload.
8. Restore Wi-Fi and use **Retry Failed**.
9. Confirm the server resumes and finalizes the file.
10. Only then move to larger batches.

This staged approach verifies the complete path—picker, temporary storage, authentication, local network, server write permissions, external drive, resume behavior, and final media readability—before committing significant time or storage.
