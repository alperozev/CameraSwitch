
import Foundation
import AVFoundation

final class AudioManager: NSObject {

    let audioOutput = AVCaptureAudioDataOutput()

    func configureAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()

        try audioSession.setCategory(
            .playAndRecord,
            mode: .videoRecording,
            options: [.defaultToSpeaker]
        )

        try audioSession.setActive(true)
    }

    func requestPermission(
        completion: @escaping (Bool) -> Void
    ) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }
}
