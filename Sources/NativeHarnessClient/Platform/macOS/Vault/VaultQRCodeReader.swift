import Foundation
import Vision

enum VaultQRCodeReader {
    static func messages(in image: Data) -> [String] {
        messages(VNImageRequestHandler(data: image, options: [:]))
    }

    static func messages(in file: URL) -> [String] {
        messages(VNImageRequestHandler(url: file, options: [:]))
    }

    private static func messages(_ handler: VNImageRequestHandler) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? handler.perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}
