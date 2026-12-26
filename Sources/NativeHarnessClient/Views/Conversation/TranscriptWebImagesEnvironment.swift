import SwiftUI

private struct TranscriptWebImagesKey: EnvironmentKey {
    static let defaultValue: TranscriptWebImages? = nil
}

extension EnvironmentValues {
    var transcriptWebImages: TranscriptWebImages? {
        get { self[TranscriptWebImagesKey.self] }
        set { self[TranscriptWebImagesKey.self] = newValue }
    }
}
