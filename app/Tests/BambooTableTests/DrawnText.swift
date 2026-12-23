import AppKit
import Testing
import Vision

/// The text drawn in a view, read back from its pixels.
@MainActor func drawnText(in view: NSView) throws -> [String] {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    try VNImageRequestHandler(cgImage: try #require(bitmap.cgImage)).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

@MainActor func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
