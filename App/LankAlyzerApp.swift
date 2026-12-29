import SwiftUI
import LankCore

@main
struct LankAlyzerApp: App {
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            root
                .environment(model)
                .onOpenURL { model.ingest(url: $0) }
                .task {
                    model.start()
                    #if DEBUG
                    if let t = DebugLaunch.value("-import") { model.importAirScan(t) }
                    #endif
                }
        }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if let page = DebugLaunch.value("-show") { DebugPage(name: page).preferredColorScheme(.light) } else { RootView() }
        #else
        RootView()
        #endif
    }
}
