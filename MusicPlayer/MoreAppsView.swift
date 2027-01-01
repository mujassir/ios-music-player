import SwiftUI
#if os(iOS)
import StoreKit
import UIKit
#endif

/// Settings → More from Mujassir: the developer's other apps. Tapping one opens
/// its App Store page inside Cassette, so it can be downloaded without leaving.
/// On the Mac, where the in-app page isn't available, it opens the App Store.
struct MoreAppsView: View {
    struct App: Identifiable {
        /// The App Store Apple ID.
        let id: Int
        let name: String
        let subtitle: LocalizedStringResource
        /// An image in Assets.xcassets.
        let icon: String
    }

    static let apps: [App] = [
        App(id: 6838771772, name: "RunCheck", subtitle: "Walk & run stats", icon: "MoreAppsRunCheck"),
        App(id: 6838749858, name: "Offload", subtitle: "Move videos to the cloud", icon: "MoreAppsOffload"),
    ]

    #if os(macOS)
    @Environment(\.openURL) private var openURL
    #endif

    var body: some View {
        List(Self.apps) { app in
            Button {
                open(app)
            } label: {
                HStack(spacing: 12) {
                    Image(app.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(.quaternary, lineWidth: 0.5)
                        }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: app.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(app.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHint(Text("Opens in the App Store"))
        }
        .navigationTitle("More from Mujassir")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func open(_ app: App) {
        #if os(iOS)
        AppStorePage.show(appID: app.id)
        #else
        openURL(AppStorePage.url(appID: app.id))
        #endif
    }
}

/// Shows an app's App Store page over the current screen, or opens the
/// App Store if the page can't load.
@MainActor
enum AppStorePage {
    static func url(appID: Int) -> URL {
        URL(string: "https://apps.apple.com/app/id\(appID)")!
    }

    #if os(iOS)
    private static let delegate = Delegate()

    static func show(appID: Int) {
        let storeURL = url(appID: appID)
        guard let presenter = topViewController() else {
            UIApplication.shared.open(storeURL)
            return
        }
        // A second tap while a store page is already up does nothing.
        guard !(presenter is SKStoreProductViewController) else { return }
        let store = SKStoreProductViewController()
        store.delegate = delegate
        presenter.present(store, animated: true)
        store.loadProduct(withParameters: [SKStoreProductParameterITunesItemIdentifier: NSNumber(value: appID)]) { loaded, _ in
            guard !loaded else { return }
            Task { @MainActor in
                // If the person already closed the page, leave it closed.
                guard store.presentingViewController != nil, !store.isBeingDismissed else { return }
                store.dismiss(animated: true) { UIApplication.shared.open(storeURL) }
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private final class Delegate: NSObject, SKStoreProductViewControllerDelegate {
        func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
            viewController.dismiss(animated: true)
        }
    }
    #endif
}
