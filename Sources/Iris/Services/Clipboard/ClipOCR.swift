import Foundation
import ImageIO
import Vision

/// Search inside images (DECISIONS I-123): on-device Vision text recognition of image clips,
/// one at a time at background priority, the result kept in the clip's record (so each image
/// is read once). Nothing leaves the Mac. Off with `clipboard.ocr`.
@MainActor
final class ClipOCR {
    /// Image file → recognised text ("" = nothing found). Swappable for tests.
    var recognize: @Sendable (URL) async -> String? = { url in await ClipOCR.vision(url) }
    /// Called on the main actor with each result.
    var onResult: (UUID, String) -> Void = { _, _ in }
    var enabled: () -> Bool = { IrisPrefs.bool(ClipboardPrefs.Key.ocr) }

    private var queue: [(UUID, URL)] = []
    private var running = false
    /// Resolved when the queue drains (tests).
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    var pending: Int { queue.count + (running ? 1 : 0) }

    func enqueue(_ id: UUID, _ url: URL) {
        guard enabled(), !queue.contains(where: { $0.0 == id }) else { return }
        queue.append((id, url))
        pump()
    }

    func cancelAll() { queue.removeAll() }

    /// Waits until nothing is queued or running (tests).
    func idle() async {
        if queue.isEmpty && !running { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func pump() {
        guard !running else { return }
        guard !queue.isEmpty else {
            idleWaiters.forEach { $0.resume() }
            idleWaiters = []
            return
        }
        running = true
        let (id, url) = queue.removeFirst()
        let recognize = recognize
        Task.detached(priority: .background) {
            let text = await recognize(url)
            await MainActor.run {
                if let text { self.onResult(id, text) }
                self.running = false
                self.pump()
            }
        }
    }

    /// Vision's accurate recognizer, automatic language, with language correction. Lines joined
    /// by newlines; capped at 20 000 characters.
    nonisolated static func vision(_ url: URL) async -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 3000,
              ] as CFDictionary) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return String(lines.joined(separator: "\n").prefix(20_000))
    }
}
