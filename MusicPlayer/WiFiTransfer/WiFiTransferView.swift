#if os(iOS)
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Runs Wi-Fi Transfer for the screen that shows it: start, stop, uploads in progress, inactivity timeout.
@MainActor
final class WiFiTransfer: ObservableObject {
    enum State: Equatable {
        case stopped(reason: String?)
        case starting
        case running(address: String)
    }

    struct Upload: Identifiable {
        enum Status: Equatable { case receiving, added, failed(String) }
        let id: UUID
        var name: String
        var size: Int64
        var received: Int64 = 0
        var status: Status = .receiving
    }

    /// Stops after this long with no requests and nothing uploading.
    static let idleTimeout: TimeInterval = 10 * 60

    @Published private(set) var state: State = .stopped(reason: nil)
    @Published private(set) var pin = ""
    @Published private(set) var uploads: [Upload] = []

    private let library: LibraryStore
    private var server: WiFiTransferServer?
    private var idleTimer: Timer?
    private var lastActivity = Date()
    private var rescan: Task<Void, Never>?

    init(library: LibraryStore) {
        self.library = library
    }

    var isRunning: Bool {
        if case .stopped = state { return false }
        return true
    }

    func start() {
        guard !isRunning else { return }
        guard let ip = Self.wifiAddress() else {
            state = .stopped(reason: "Connect this device to Wi-Fi, on the same network as your computer.")
            return
        }
        let staging = LibraryStore.transferStagingDirectory
        // Leftovers from an earlier session that was cut short.
        for leftover in (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: leftover)
        }
        let server = WiFiTransferServer(inbox: LibraryStore.inboxDirectory, staging: staging)
        server.onReady = { [weak self, weak server] port in
            guard let self, let server, server === self.server else { return }
            self.state = .running(address: "http://\(ip):\(port)")
        }
        server.onStopped = { [weak self, weak server] reason in
            guard let self, let server, server === self.server else { return }
            self.stop(reason: reason)
        }
        server.onEvent = { [weak self, weak server] event in
            guard let self, let server, server === self.server else { return }
            self.handle(event)
        }
        self.server = server
        pin = server.pin
        uploads = []
        state = .starting
        lastActivity = Date()
        server.start()
        UIApplication.shared.isIdleTimerDisabled = true
        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdle() }
        }
    }

    func stop(reason: String? = nil) {
        server?.stop()
        server = nil
        idleTimer?.invalidate()
        idleTimer = nil
        pin = ""
        UIApplication.shared.isIdleTimerDisabled = false
        for index in uploads.indices where uploads[index].status == .receiving {
            uploads[index].status = .failed("Stopped")
        }
        state = .stopped(reason: reason)
    }

    private func checkIdle() {
        guard isRunning, !uploads.contains(where: { $0.status == .receiving }) else { return }
        if Date().timeIntervalSince(lastActivity) > Self.idleTimeout {
            stop(reason: "Stopped after \(Int(Self.idleTimeout / 60)) minutes without activity.")
        }
    }

    private func handle(_ event: WiFiTransferServer.Event) {
        lastActivity = Date()
        switch event {
        case .activity:
            break
        case .began(let id, let name, let size):
            uploads.insert(Upload(id: id, name: name, size: size), at: 0)
        case .progress(let id, let received):
            update(id) { $0.received = received }
        case .finished(let id, let url):
            update(id) {
                $0.received = $0.size
                $0.status = .added
            }
            if url.pathExtension.lowercased() == "zip" {
                library.importZIP(url, removeAfterImport: true)
            } else {
                scheduleRescan()
            }
        case .failed(let id, let reason):
            update(id) { $0.status = .failed(reason) }
        case .tooManyWrongPINs:
            stop(reason: "Stopped after \(WiFiTransferServer.maxWrongPINs) wrong PINs. Start again for a new PIN.")
        }
    }

    private func update(_ id: UUID, _ change: (inout Upload) -> Void) {
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        change(&uploads[index])
    }

    /// Indexes the Inbox once a burst of uploads settles, rather than after every song.
    private func scheduleRescan() {
        rescan?.cancel()
        rescan = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.library.indexInbox()
        }
    }

    /// This device's IPv4 address on Wi-Fi (`en0`).
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: interface.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}

struct WiFiTransferView: View {
    @EnvironmentObject private var app: AppModel
    @StateObject private var transfer = WiFiTransfer(library: AppModel.shared.library)

    var body: some View {
        List {
            switch transfer.state {
            case .stopped(let reason):
                Section {
                    Button {
                        transfer.start()
                    } label: {
                        Label("Start Wi-Fi Transfer", systemImage: "wifi")
                    }
                } footer: {
                    Text(reason ?? "Add songs from a computer on the same Wi-Fi network, using its web browser. No cable or account needed.")
                }
            case .starting:
                Section {
                    HStack {
                        ProgressView()
                        Text("Starting\u{2026}")
                            .foregroundStyle(.secondary)
                            .padding(.leading, 8)
                    }
                }
            case .running(let address):
                runningSections(address: address)
            }

            if !transfer.uploads.isEmpty {
                Section("Received") {
                    ForEach(transfer.uploads) { upload in
                        UploadRow(upload: upload)
                    }
                }
            }

            if let progress = app.library.importProgress {
                Section {
                    ProgressView(value: progress) {
                        Text(app.library.statusMessage)
                            .font(.footnote)
                    }
                }
            }
        }
        .navigationTitle("Wi-Fi Transfer")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { transfer.start() }
        .onDisappear { transfer.stop() }
    }

    @ViewBuilder
    private func runningSections(address: String) -> some View {
        Section {
            VStack(spacing: 14) {
                Text("On your computer, open this address in a web browser:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(address)
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if let qr = QRCode.image(for: address) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 150, height: 150)
                        .accessibilityLabel("QR code for \(address)")
                }
                Divider()
                Text("Then enter this PIN:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(transfer.pin)
                    .font(.system(size: 40, weight: .bold, design: .monospaced))
                    .tracking(6)
                    .accessibilityLabel("PIN \(transfer.pin.map(String.init).joined(separator: " "))")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } footer: {
            Text("Keep this screen open while files are sent. Your computer must be on the same Wi-Fi network. Wi-Fi Transfer stops when you leave this screen or after \(Int(WiFiTransfer.idleTimeout / 60)) minutes without activity.")
        }

        Section {
            Button(role: .destructive) {
                transfer.stop()
            } label: {
                Label("Stop Wi-Fi Transfer", systemImage: "stop.circle")
            }
        }
    }
}

private struct UploadRow: View {
    let upload: WiFiTransfer.Upload

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(upload.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                status
            }
            if upload.status == .receiving {
                ProgressView(value: upload.size > 0 ? Double(upload.received) / Double(upload.size) : 0)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch upload.status {
        case .receiving:
            Text(ByteCountFormatter.string(fromByteCount: upload.received, countStyle: .file))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        case .added:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Added")
        case .failed(let reason):
            Text(reason)
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}

private enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
#endif
