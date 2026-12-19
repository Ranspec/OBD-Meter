import SwiftUI

@main
struct OBDMeterApp: App {
    @ObservedObject private var model: AppModel

    init() {
        // Created at launch (also when iOS relaunches the app in the background for Bluetooth),
        // so the Bluetooth connection and an interrupted recording are restored without opening a window.
        model = AppModel.shared
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(model)
        }
    }
}
