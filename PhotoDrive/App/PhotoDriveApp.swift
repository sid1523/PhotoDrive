import SwiftUI

@main
struct PhotoDriveApp: App {
    @StateObject private var configurationStore = NetworkConfigStore()
    @StateObject private var pickerViewModel = PhotoPickerViewModel()
    @StateObject private var transferManager = TransferManager()

    var body: some Scene {
        WindowGroup {
            MainDashboard()
                .environmentObject(configurationStore)
                .environmentObject(pickerViewModel)
                .environmentObject(transferManager)
        }
    }
}
