import SwiftUI

struct VoiceCallScreen: View {
    let payload: VoiceCallPayload

    var body: some View {
        #if targetEnvironment(simulator)
        Text("Voice calling is not available on Simulator")
            .font(.headline)
            .foregroundColor(.gray)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        #else
        NativeVoiceCallScreen(payload: payload)
        #endif
    }
}
