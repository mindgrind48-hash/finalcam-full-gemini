import SharedCore
import SwiftUI

@main
struct FinalCamApp: App {
    @State private var permissions = PermissionManager()

    var body: some Scene {
        WindowGroup {
            RootShellView(permissions: permissions)
                .preferredColorScheme(.dark)
        }
    }
}
