import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var controller: AppController?

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }
}

@main
struct V2RayXApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var controller: AppController

    init() {
        let ctrl = AppController()
        _controller = State(initialValue: ctrl)
        ctrl.bootstrap()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(controller: controller)
                .onAppear {
                    appDelegate.controller = controller
                }
        } label: {
            MenuBarIconLabel(isRunning: controller.isCoreRunning, isLocked: controller.isLocked)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .menuBarExtraStyle(.menu)

        Window("V2RayX Configuration", id: "config") {
            ConfigWindowView(controller: controller)
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 860, height: 600)

        Window("Unlock V2RayX", id: "unlock") {
            UnlockWindowView(controller: controller)
                .frame(width: 360, height: 180)
        }
        .windowResizability(.contentSize)
    }
}

private struct MenuBarIconLabel: View {
    let isRunning: Bool
    let isLocked: Bool

    var body: some View {
        let assetName = (isRunning && !isLocked) ? "statusBarIcon" : "statusBarIcon_disabled"
        if let nsImage = NSImage(named: assetName) {
            let image: NSImage = {
                let copy = nsImage.copy() as? NSImage ?? nsImage
                copy.isTemplate = isRunning && !isLocked
                return copy
            }()
            Image(nsImage: image)
        } else {
            Image(systemName: isLocked ? "lock.fill" : (isRunning ? "network" : "network.slash"))
        }
    }
}

private struct UnlockWindowView: View {
    let controller: AppController
    @Environment(\.dismiss) private var dismiss
    @State private var password: String = ""
    @State private var errorText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Decrypt V2RayX Configurations")
                .font(.headline)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { attemptUnlock() }
            if !errorText.isEmpty {
                Text(errorText)
                    .foregroundStyle(.red)
                    .font(.caption)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Unlock") { attemptUnlock() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func attemptUnlock() {
        if controller.unlock(password: password) {
            password = ""
            errorText = ""
            dismiss()
        } else {
            errorText = controller.lastError ?? "Invalid password."
        }
    }
}
