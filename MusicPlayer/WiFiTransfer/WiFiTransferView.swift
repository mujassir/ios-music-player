#if os(iOS)
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI
import UIKit

/// Runs Wi-Fi Transfer for the screen that shows it: waits for a network, start, stop, uploads
/// in progress, inactivity timeout.
@MainActor
final class WiFiTransfer: ObservableObject {
    /// How a computer can reach this device.
    enum Network: Equatable {
        /// Joined to a Wi-Fi network (a router, or another device's hotspot).
        case wifi(ip: String)
        /// This iPhone's Personal Hotspot is on; computers joined to it can reach it.
        case hotspot(ip: String)

        var ip: String {
            switch self {
            case .wifi(let ip), .hotspot(let ip): return ip
            }
        }
    }

    enum State: Equatable {
        case stopped(reason: String?)
        /// Wanted to run, but there is no Wi-Fi or hotspot; starts by itself once there is.
        case waitingForNetwork
        case starting
        case running(address: String, network: Network)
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
    private var port: UInt16?
    private var idleTimer: Timer?
    private var lastActivity = Date()
    private var rescan: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var recheck: Task<Void, Never>?

    init(library: LibraryStore) {
        self.library = library
    }

    var isRunning: Bool {
        switch state {
        case .starting, .running: return true
        case .stopped, .waitingForNetwork: return false
        }
    }

    /// Starts now if there is a network, otherwise waits for one.
    func start() {
        guard !isRunning else { return }
        watchNetwork()
        if let network = Self.currentNetwork() {
            startServer(on: network)
        } else {
            state = .waitingForNetwork
        }
    }

    func stop(reason: String? = nil) {
        stopServer()
        pathMonitor?.cancel()
        pathMonitor = nil
        recheck?.cancel()
        state = .stopped(reason: reason)
    }

    private func startServer(on network: Network) {
        let staging = LibraryStore.transferStagingDirectory
        // Leftovers from an earlier session that was cut short.
        for leftover in (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: leftover)
        }
        let server = WiFiTransferServer(inbox: LibraryStore.inboxDirectory, staging: staging)
        server.onReady = { [weak self, weak server] port in
            guard let self, let server, server === self.server else { return }
            self.port = port
            // The network may have changed while the listener started.
            let current = Self.currentNetwork() ?? network
            self.state = .running(address: "http://\(current.ip):\(port)", network: current)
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
        state = .starting
        lastActivity = Date()
        server.start()
        UIApplication.shared.isIdleTimerDisabled = true
        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdle() }
        }
    }

    private func stopServer() {
        server?.stop()
        server = nil
        port = nil
        idleTimer?.invalidate()
        idleTimer = nil
        pin = ""
        UIApplication.shared.isIdleTimerDisabled = false
        for index in uploads.indices where uploads[index].status == .receiving {
            uploads[index].status = .failed("Connection lost")
        }
    }

    // MARK: - Network

    private func watchNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
    }

    private func networkChanged() {
        apply(Self.currentNetwork())
        // Addresses can show up a moment after the path changes (turning on Personal Hotspot, say).
        recheck?.cancel()
        recheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.apply(Self.currentNetwork())
        }
    }

    private func apply(_ network: Network?) {
        switch (state, network) {
        case (.waitingForNetwork, let network?):
            startServer(on: network)
        case (.starting, nil), (.running, nil):
            stopServer()
            state = .waitingForNetwork
        case (.running(_, let old), let network?) where old != network:
            if let port {
                state = .running(address: "http://\(network.ip):\(port)", network: network)
            }
        default:
            break
        }
    }

    /// Wi-Fi first (`en0`), else Personal Hotspot (`bridge100`, usually 172.20.10.1).
    static func currentNetwork() -> Network? {
        let addresses = ipv4Addresses()
        if let ip = addresses["en0"] {
            return .wifi(ip: ip)
        }
        if let ip = addresses.first(where: { $0.key.hasPrefix("bridge") })?.value {
            return .hotspot(ip: ip)
        }
        return nil
    }

    /// IPv4 addresses by interface name, leaving out self-assigned (169.254.x.x) ones.
    private static func ipv4Addresses() -> [String: String] {
        var result: [String: String] = [:]
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return result }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  interface.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard !ip.hasPrefix("169.254.") else { continue }
            result[String(cString: interface.ifa_name)] = ip
        }
        return result
    }

    // MARK: - Uploads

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
            case .waitingForNetwork:
                NoNetworkGuide()
            case .starting:
                Section {
                    HStack {
                        ProgressView()
                        Text("Starting\u{2026}")
                            .foregroundStyle(.secondary)
                            .padding(.leading, 8)
                    }
                }
            case .running(let address, let network):
                runningSections(address: address, network: network)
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
    private func runningSections(address: String, network: WiFiTransfer.Network) -> some View {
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
            Text("\(networkHint(network)) Keep this screen open while files are sent; Wi-Fi Transfer stops when you leave it or after \(Int(WiFiTransfer.idleTimeout / 60)) minutes without activity.")
        }

        Section {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("Open Cassette Settings", systemImage: "gear")
            }
        } header: {
            Text("Page won\u{2019}t open?")
        } footer: {
            Text("Check that the computer is on the same network, then make sure Local Network is on for Cassette in Settings. Some guest and office Wi-Fi networks block devices from reaching each other; Personal Hotspot works instead.")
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

private func networkHint(_ network: WiFiTransfer.Network) -> String {
    switch network {
    case .wifi:
        return "Your computer must be on the same Wi-Fi network as this \(UIDevice.current.model)."
    case .hotspot:
        return "Your computer must be joined to this \(UIDevice.current.model)\u{2019}s Personal Hotspot. Songs go straight from the computer and don\u{2019}t use mobile data."
    }
}

/// Shown while there is no Wi-Fi or Personal Hotspot: how to connect. Wi-Fi Transfer starts by itself once connected.
private struct NoNetworkGuide: View {
    private let device = UIDevice.current.model

    var body: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("Not connected to Wi-Fi")
                    .font(.headline)
                Text("Wi-Fi Transfer needs this \(device) and your computer on the same network. Connect in one of these ways:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }

        Section {
            GuideStep(
                number: 1,
                title: "Join the same Wi-Fi",
                detail: "On this \(device), open Settings \u{203A} Wi-Fi and choose the network your computer is on."
            )
            GuideStep(
                number: 2,
                title: "Or use Personal Hotspot",
                detail: "Open Settings \u{203A} Personal Hotspot and turn on Allow Others to Join. On your computer, choose this \(device) in the Wi-Fi menu. Songs go straight across and don\u{2019}t use mobile data."
            )
            GuideStep(
                number: 3,
                title: "Or join your computer\u{2019}s hotspot",
                detail: "If your computer shares its own hotspot, join it from Settings \u{203A} Wi-Fi on this \(device)."
            )
        } footer: {
            HStack(spacing: 8) {
                ProgressView()
                Text("Waiting for a connection. Wi-Fi Transfer starts by itself once you\u{2019}re connected.")
            }
            .padding(.top, 4)
        }
    }
}

private struct GuideStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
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
