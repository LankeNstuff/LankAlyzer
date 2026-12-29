import SwiftUI
import LankCore

@main
struct LankAlyzerApp: App {
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.ingest(url: $0) }
                .task {
                    model.start()
                    #if DEBUG
                    // "-import <text>" stands in for a paste in automated screenshots.
                    let a = ProcessInfo.processInfo.arguments
                    if let i = a.firstIndex(of: "-import"), i + 1 < a.count { model.importAirScan(a[i + 1]) }
                    #endif
                }
        }
    }
}
