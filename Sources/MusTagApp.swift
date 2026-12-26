import SwiftUI

@main
struct MusTagApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var pro = ProStore(client: .configured())
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(model)
                .environmentObject(pro)
                .tint(model.selectedTab == .search ? .indigo : .blue)
                .task { await model.load() }
                .task { await pro.observe() }
                .task(id: scenePhase) {
                    if scenePhase == .active { await pro.refresh() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.checkForExternalRemovals() }
                    else { Task { await model.persistNow() } }
                }
        }
    }
}
