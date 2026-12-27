import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Metal

@main
enum CameraCaptureSmoke {
    enum Failure: Error { case arguments, setup, file, dimensions, orientation }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.arguments }
        guard let device = MTLCreateSystemDefaultDevice() else { Darwin.exit(78) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let capture = GModCameraCapture(documentsRoot: root)
        // 192-byte source rows exercise the camera's 256-byte readback stride.
        let width = 48, height = 32
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor),
              let queue = device.makeCommandQueue(),
              let commands = queue.makeCommandBuffer() else { throw Failure.setup }
        var bgra = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                if y >= 16 { bgra += [255, 0, 0, 255] }
                else if x < 16 { bgra += [0, 0, 255, 255] }
                else { bgra += [0, 255, 0, 255] }
            }
        }
        bgra.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        Darwin.alarm(30)
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            capture.request { continuation.resume(with: $0) }
            capture.encodeIfNeeded(texture: texture, commandBuffer: commands)
            commands.commit()
        }
        guard url.deletingLastPathComponent().path == root.appendingPathComponent("screenshots").path,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source), type as String == "public.jpeg",
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.file }
        guard image.width == width, image.height == height else { throw Failure.dimensions }

        // Crop in image coordinates before converting one pixel to RGBA.
        for (x, y, channel) in [(8, 8, 0), (32, 8, 1), (8, 24, 2)] {
            guard let pixel = image.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)),
                  let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.setup }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let correct = withExtendedLifetime(context) {
                bytes[channel] > 200 && bytes[(channel + 1) % 3] < 55 && bytes[(channel + 2) % 3] < 55
            }
            guard correct else { throw Failure.orientation }
        }
        print("Metal camera JPEG passed (48x32, orientation and BGRA channels verified)")
    }
}
