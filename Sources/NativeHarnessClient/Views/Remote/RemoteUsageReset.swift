import SwiftUI
import YardletRemote

struct RemoteUsageResetButton: View {
    let load: @MainActor () async -> RemoteUsageReset?
    let use: @MainActor (String) async -> RemoteUsageReset?
    @State private var reset: RemoteUsageReset?
    @State private var showsConfirmation = false
    @State private var pending = false
    @State private var failed = false

    var body: some View {
        Group {
            if let reset, let count = reset.offeredCount {
                UsageResetButtonContent(count: count, showsConfirmation: $showsConfirmation) {
                    UsageResetConfirmationContent(reset.confirmation(isPending: pending, hasFailed: failed),
                        close: { showsConfirmation = false }, use: {
                            pending = true; failed = false
                            Task {
                                if let answer = await use(reset.token) { self.reset = answer } else { failed = true }
                                pending = false
                            }
                        })
                }
            }
        }
        .task { reset = await load() }
        .onChange(of: showsConfirmation) { _, shown in
            if !shown && !pending { Task { reset = await load(); failed = false } }
        }
        .onChange(of: pending) { _, running in
            if !running && !showsConfirmation { Task { reset = await load(); failed = false } }
        }
    }
}
