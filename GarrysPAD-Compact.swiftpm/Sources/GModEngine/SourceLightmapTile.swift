import Foundation

/// A view of the BSP lighting lump, not a second lightmap atlas. Re-evaluate
/// only affected faces, including every directional sample and its gutter.
public struct SourceLightmapTile: Sendable, Equatable {
    public let map: SourceBSPFaceLightmap
    public let styles: [Int]
    public let initial: [Float]
    public let x, y, planes: Int
    public var width: Int { (map.width+2)*planes }
    public var height: Int { map.height+2 }

    public init(map: SourceBSPFaceLightmap, styles: [Int], initial: [Float], x: Int, y: Int, planes: Int) {
        self.map = map
        self.styles = styles
        self.initial = initial
        self.x = x
        self.y = y
        self.planes = planes
    }

    public func texels(for switches: [Int:Bool], atlasWidth: Int, atlasHeight: Int) -> Data? {
        guard styles.count == map.styleCount, initial.count == styles.count,
              (1...2048).contains(atlasWidth), (1...4096).contains(atlasHeight),
              planes == 1 || planes == 4, planes <= map.bumpSampleCount, x >= 0, y >= 0,
              x <= atlasWidth-width, y <= atlasHeight-height else { return nil }
        var weights = initial
        for (i,style) in styles.enumerated() {
            if let on = switches[style] {
                weights[i] = on ? (initial[i] > 0 ? initial[i] : SourceSceneColor.lightStyle(0)) : 0
            }
        }
        guard weights != initial else { return nil }
        let stride = map.width+2
        let alpha = Float16(planes == 4 ? Float(stride)/Float(atlasWidth) : 1).bitPattern.littleEndian
        func half(_ v: Float) -> UInt16 {
            Float16(max(0,min(65504,v))).bitPattern.littleEndian
        }
        var result = Data(count:width*height*8)
        for direction in 0..<planes {
            guard let pixels = map.basePlane(weights:weights,bumpSample:direction) else { return nil }
            result.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to:UInt16.self)
                for row in 0..<height {
                    let src = min(map.height-1,max(0,row-1))*map.width
                    for col in 0..<stride {
                        let v = pixels[src+min(map.width-1,max(0,col-1))]
                        let i = (row*width+direction*stride+col)*4
                        dst[i] = half(v.x)
                        dst[i+1] = half(v.y)
                        dst[i+2] = half(v.z)
                        dst[i+3] = alpha
                    }
                }
            }
        }
        return result
    }
}
