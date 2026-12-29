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
                .task { model.start() }
        }
    }
}
