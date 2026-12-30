import SwiftUI

@main
struct NovaPlayerApp: App {
    var body: some Scene {
        WindowGroup {
            PlayerView()
                .preferredColorScheme(.dark)
                .tint(.mint)
        }
    }
}
