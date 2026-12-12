import CoreGraphics
import RealityKit
import UIKit
import simd

/// 生成地球画面中的各个模型。打包的文件或网格有问题时直接终止，避免显示不完整的地球。
@MainActor
enum GlobeModels {
    // 光晕图片中，球体边缘到中心的距离占图片一半宽度的比例。
    private static let glowEdge = 1 / 1.3

    static func ocean() -> ModelEntity {
        ModelEntity(
            mesh: sphereMesh(stepDegrees: 2),
            materials: [surface(UIColor(red: 0.035, green: 0.04, blue: 0.055, alpha: 1))]
        )
    }

    static func land() -> ModelEntity {
        do {
            let land = try ModelEntity.loadModel(named: "land")
            land.model!.materials = [surface(UIColor(red: 0.25, green: 0.26, blue: 0.29, alpha: 1))]
            return land
        } catch {
            fatalError("陆地模型无法读取：\(error)")
        }
    }

    /// 球体边缘外的光晕，是一张放在球心、朝向相机的图片。
    static func glow() -> ModelEntity {
        var material = UnlitMaterial(color: UIColor(red: 0.72, green: 0.74, blue: 0.95, alpha: 1))
        material.blending = .transparent(opacity: .init(scale: 1, texture: .init(glowTexture())))
        let size = Float(2 / glowEdge)
        return ModelEntity(mesh: .generatePlane(width: size, height: size), materials: [material])
    }

    static func routes(_ mesh: GlobeTubeMesh, color: UIColor, opacity: Float) -> ModelEntity {
        var material = UnlitMaterial(color: color)
        if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return ModelEntity(
            mesh: makeMesh(positions: mesh.positions, normals: mesh.normals, triangles: mesh.triangles),
            materials: [material]
        )
    }

    /// 贴近地面的圆点，尺寸单位为 pt，由地球视图按缩放比例换算。
    static func airport(direction: SIMD3<Double>, color: UIColor) -> Entity {
        let entity = Entity()
        let outer = ModelEntity(mesh: .generatePlane(width: 10, depth: 10, cornerRadius: 5), materials: [
            UnlitMaterial(color: color),
        ])
        // 用球体而不是圆片：比航线末端的细管更粗，不会被遮住，从侧面看也在圆点中央。
        let inner = ModelEntity(mesh: .generateSphere(radius: 2.5), materials: [UnlitMaterial(color: .white)])
        entity.addChild(outer)
        entity.addChild(inner)
        // 圆片的正面原本朝上，转到朝向地球外侧。
        entity.orientation = simd_quatf(from: [0, 1, 0], to: SIMD3<Float>(direction))
        entity.position = SIMD3<Float>(direction * GlobeArc.groundRadius)
        return entity
    }

    /// 沿选中航线移动的亮点，尺寸单位为 pt。
    static func movingDot() -> ModelEntity {
        ModelEntity(mesh: .generateSphere(radius: 3.5), materials: [UnlitMaterial(color: .white)])
    }

    private static func surface(_ color: UIColor) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: 1, isMetallic: false)
    }

    private static func sphereMesh(stepDegrees: Int) -> MeshResource {
        let rows = 180 / stepDegrees
        let columns = 360 / stepDegrees
        var positions: [SIMD3<Float>] = []
        var triangles: [UInt32] = []
        for row in 0...rows {
            for column in 0...columns {
                positions.append(SIMD3<Float>(GlobePosition.direction(
                    latitude: Double(row * stepDegrees) - 90, longitude: Double(column * stepDegrees) - 180
                )))
            }
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let a = UInt32(row * (columns + 1) + column)
                let c = a + UInt32(columns + 1)
                triangles += [a, a + 1, c, a + 1, c + 1, c]
            }
        }
        return makeMesh(positions: positions, normals: positions, triangles: triangles)
    }

    private static func makeMesh(
        positions: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32]
    ) -> MeshResource {
        var descriptor = MeshDescriptor()
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(triangles)
        do {
            return try MeshResource.generate(from: [descriptor])
        } catch {
            fatalError("地球网格无法生成：\(error)")
        }
    }

    private static func glowTexture() -> TextureResource {
        let size = 512
        let space = CGColorSpaceCreateDeviceGray()
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        // 越亮越不透明：在球体边缘最亮，向外逐渐消失。
        let stops: [(position: CGFloat, brightness: CGFloat)] = [
            (0, 0.6), (glowEdge, 0.6), (glowEdge * 1.015, 0.24), (glowEdge * 1.05, 0.08),
            (glowEdge * 1.12, 0.02), (1, 0),
        ]
        let gradient = CGGradient(
            colorsSpace: space, colors: stops.map { CGColor(gray: $0.brightness, alpha: 1) } as CFArray,
            locations: stops.map(\.position)
        )!
        let center = CGPoint(x: size / 2, y: size / 2)
        context.drawRadialGradient(
            gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(size) / 2, options: []
        )
        do {
            return try TextureResource.generate(from: context.makeImage()!, options: .init(semantic: .raw))
        } catch {
            fatalError("光晕图片无法生成：\(error)")
        }
    }
}
