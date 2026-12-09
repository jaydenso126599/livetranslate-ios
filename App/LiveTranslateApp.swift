import SwiftUI
import AVFoundation

@main
struct LiveTranslateApp: App {
    init() {
        // Audio session so PiP keeps working with Bluetooth earphones.
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
