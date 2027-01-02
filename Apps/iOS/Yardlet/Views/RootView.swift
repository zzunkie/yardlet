import SwiftUI
import UIKit
import YardletRemote

struct RootView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    private var isCovered: Bool { model.lock.isLocked || (model.lock.isEnabled && scenePhase != .active) }

    var body: some View {
        @Bindable var model = model
        Group {
            if let session = model.session {
                HomeView(session: session)
                    .id(session.id)
            } else {
                WelcomeView()
            }
        }
        .background(YardletPalette.background.ignoresSafeArea())
        .tint(YardletPalette.primary)
        .onChange(of: isCovered, initial: true) { _, covered in
            LockCover.shared.show(covered, lock: model.lock)
            model.refreshPresence()
        }
        .alert("Connect to this Mac?", isPresented: Binding(get: { model.linkToConfirm != nil && !isCovered },
                                                            set: { if !$0 && !isCovered { model.linkToConfirm = nil } }),
               presenting: model.linkToConfirm) { link in
            Button("Connect") { Task { await model.pair(link) } }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text("This link pairs this phone with \(link.name). Connect only to a Mac you use; it will see this phone's name and can send it notifications.")
        }
        .alert("Couldn't connect", isPresented: Binding(get: { model.pairingError != nil && !isCovered },
                                                       set: { if !$0 && !isCovered { model.pairingError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.pairingError ?? "")
        }
        .alert("Turn on App Lock?", isPresented: Binding(get: { model.suggestsAppLock && !isCovered },
                                                         set: { if !$0 && !isCovered { model.suggestsAppLock = false } })) {
            Button("Turn On") { Task { await model.lock.setEnabled(true) } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("This phone can now use your Mac. App Lock asks for Face ID or your passcode each time you open Yardlet, so someone holding your phone can't.")
        }
        .alert("A new device wants to connect", isPresented: Binding(get: { linkRequest != nil && !isCovered },
                                                                     set: { _ in }),
               presenting: linkRequest) { request in
            Button("Allow") { model.session?.answerLink(request.id, approve: true) }
            Button("Refuse", role: .cancel) { model.session?.answerLink(request.id, approve: false) }
        } message: { request in
            let device = request.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "A new device")
            Text("Number \(PushNotice.spaced(request.code))") + Text(verbatim: "\n\n")
                + Text("Allow it only if \(device) shows the same number. Refuse a device you don't know.")
        }
    }

    private var linkRequest: HostSession.LinkRequest? { model.session?.linkRequests.first }
}

struct LockView: View {
    let lock: AppLock

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 40))
                .foregroundStyle(YardletPalette.onSurfaceVariant)
            Text("Yardlet is locked")
                .font(.headline)
                .foregroundStyle(YardletPalette.onSurface)
            if lock.isLocked {
                Button("Unlock") { Task { await lock.unlock() } }
                    .prominentButton()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YardletPalette.background)
        .tint(YardletPalette.primary)
    }
}

@MainActor
final class LockCover {
    static let shared = LockCover()
    private var window: UIWindow?
    private weak var coveredKeyWindow: UIWindow?
    private var wanted: (covered: Bool, lock: AppLock)?
    private var sceneObservers: [NSObjectProtocol] = []

    func show(_ covered: Bool, lock: AppLock) {
        wanted = (covered, lock)
        guard covered else {
            guard let window, !window.isHidden else { return }
            window.isHidden = true
            (coveredKeyWindow ?? appWindow(in: window.windowScene))?.makeKey()
            coveredKeyWindow = nil
            return
        }
        if window == nil {
            guard let scene = Self.scene else {
                watchForScene()
                return
            }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.rootViewController = UIHostingController(rootView: LockView(lock: lock).followsAppAppearance())
            self.window = window
        }
        guard let window, window.isHidden || !window.isKeyWindow else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        coveredKeyWindow = window.windowScene?.keyWindow.flatMap { $0 === window ? nil : $0 } ?? coveredKeyWindow
        window.makeKeyAndVisible()
    }

    private static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive } ?? scenes.first
    }

    private func appWindow(in scene: UIWindowScene?) -> UIWindow? {
        scene?.windows.first { $0 !== window && !$0.isHidden && $0.windowLevel == .normal }
    }

    private func watchForScene() {
        guard sceneObservers.isEmpty else { return }
        let names = [UIScene.willConnectNotification, UIScene.willEnterForegroundNotification, UIScene.didActivateNotification]
        sceneObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { LockCover.shared.sceneAppeared() }
            }
        }
    }

    private func sceneAppeared() {
        guard Self.scene != nil else { return }
        sceneObservers.forEach(NotificationCenter.default.removeObserver)
        sceneObservers = []
        if let wanted, wanted.covered { show(true, lock: wanted.lock) }
    }
}
