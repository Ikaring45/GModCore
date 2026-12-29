import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Captures the game view's final BGRA drawable, after the view model and
/// VGUI have been composited. SwiftUI controls outside the drawable stay out.
public final class GModCameraCapture: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case busy, noFrame, incompatibleDrawable, readbackUnavailable, gpu, jpeg

        public var errorDescription: String? {
            switch self {
            case .busy: return "A screenshot is already in progress."
            case .noFrame: return "No game frame was available for capture."
            case .incompatibleDrawable: return "The display texture cannot be copied."
            case .readbackUnavailable: return "Could not allocate the screenshot buffer."
            case .gpu: return "Metal did not finish copying the screenshot."
            case .jpeg: return "Could not encode the screenshot as JPEG."
            }
        }
    }

    private struct Request: Sendable {
        let id = UUID()
        let completion: @MainActor @Sendable (Result<URL, Error>) -> Void
    }

    private let lock = NSLock()
    private let documentsRoot: URL?
    private var pending: Request?
    private var processing = false

    public init() { documentsRoot = nil }

    init(documentsRoot: URL) { self.documentsRoot = documentsRoot }

    public func request(
        completion: @escaping @MainActor @Sendable (Result<URL, Error>) -> Void
    ) {
        let request = Request(completion: completion)
        lock.lock()
        guard pending == nil, !processing else {
            lock.unlock()
            Task { @MainActor in completion(.failure(Failure.busy)) }
            return
        }
        pending = request
        lock.unlock()

        // The game may close or suspend before another drawable is acquired.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self, id = request.id] in
            lock.lock()
            guard let waiting = pending, waiting.id == id else {
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            waiting.completion(.failure(Failure.noFrame))
        }
    }

    /// Call after the last render encoder ends, before present and commit.
    func encodeIfNeeded(texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        lock.lock()
        guard let request = pending else {
            lock.unlock()
            return
        }
        pending = nil
        processing = true
        lock.unlock()

        let width = texture.width
        let height = texture.height
        guard !texture.isFramebufferOnly, texture.sampleCount == 1,
              texture.pixelFormat == .bgra8Unorm, width > 0, height > 0 else {
            finish(request, .failure(Failure.incompatibleDrawable))
            return
        }
        let row = (width * 4 + 255) & ~255
        let size = row * height
        guard size <= texture.device.maxBufferLength,
              let buffer = texture.device.makeBuffer(length: size, options: .storageModeShared),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            finish(request, .failure(Failure.readbackUnavailable))
            return
        }
        blit.label = "Camera screenshot"
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: buffer, destinationOffset: 0, destinationBytesPerRow: row,
            destinationBytesPerImage: size
        )
        blit.endEncoding()

        let pixels = Readback(buffer: buffer, width: width, height: height, row: row)
        commandBuffer.addCompletedHandler { [self] completed in
            guard completed.status == .completed else {
                finish(request, .failure(completed.error ?? Failure.gpu))
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let result = Result<URL, Error> {
                    try autoreleasepool { try pixels.writeJPEG(id: request.id, documentsRoot: documentsRoot) }
                }
                finish(request, result)
            }
        }
    }

    private func finish(_ request: Request, _ result: Result<URL, Error>) {
        lock.lock()
        processing = false
        lock.unlock()
        Task { @MainActor in request.completion(result) }
    }

    // The GPU writes this buffer once. Read it only after successful completion.
    private struct Readback: @unchecked Sendable {
        let buffer: MTLBuffer
        let width: Int
        let height: Int
        let row: Int

        func writeJPEG(id: UUID, documentsRoot: URL?) throws -> URL {
            // Keep the Metal allocation alive until ImageIO releases its provider.
            let data = Data(bytesNoCopy: buffer.contents(), count: row * height,
                            deallocator: .custom { [self] _, _ in withExtendedLifetime(self) {} })
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            let jpeg = NSMutableData()
            guard let provider = CGDataProvider(data: data as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                      bitsPerPixel: 32, bytesPerRow: row, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                      decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let destination = CGImageDestinationCreateWithData(
                    jpeg as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
                  ) else { throw Failure.jpeg }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: 0.93
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.jpeg }

            let files = FileManager.default
            let documents = try documentsRoot ?? files.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let directory = documents.appendingPathComponent("screenshots", isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("camera-\(id.uuidString).jpg")
            try (jpeg as Data).write(to: url, options: .withoutOverwriting)
            return url
        }
    }
}
