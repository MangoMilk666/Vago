import CoreGraphics
import RealityKit
import UIKit
import simd

/// 生成地球画面中的各个模型。打包的文件或网格有问题时直接终止，避免显示不完整的地球。
@MainActor
enum GlobeModels {
    // 光晕图片中，球体边缘到中心的距离占图片一半宽度的比例。
    private static let glowEdge = 1 / 1.3

    // 光晕图片只记录透明度，切换配色时重复使用。
    private static let glowTexture = makeGlowTexture()

    // 海洋、陆地、光晕和亮点创建时没有颜色，由地球视图按当前配色设置材质。
    // “飞行”和“统计”各有一个地球，网格只生成或读取一次，两者共用。
    static func ocean() -> ModelEntity { ModelEntity(mesh: oceanMesh) }

    static func land() -> ModelEntity { landModel.clone(recursive: true) }

    private static let oceanMesh = sphereMesh(stepDegrees: 2)

    private static let landModel: ModelEntity = {
        do {
            return try ModelEntity.loadModel(named: "land")
        } catch {
            fatalError("陆地模型无法读取：\(error)")
        }
    }()

    /// 球体边缘外的光晕，是一张放在球心、朝向相机的图片。
    static func glow() -> ModelEntity {
        let size = Float(2 / glowEdge)
        return ModelEntity(mesh: .generatePlane(width: size, height: size))
    }

    /// 海洋和陆地的材质。brightness 大于 0 时表面自身也发光，背光处不会太暗。
    static func surfaceMaterial(_ color: UIColor, brightness: Float) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.roughness = .init(floatLiteral: 1)
        material.metallic = .init(floatLiteral: 0)
        // 不发光时也要明确设为黑色和 0：更换材质时 RealityKit 会保留上一次的发光颜色，
        // 从日间切换到夜间后地球会一直偏亮。
        material.emissiveColor = .init(color: brightness > 0 ? color : .black)
        material.emissiveIntensity = brightness
        return material
    }

    static func glowMaterial(_ color: UIColor) -> UnlitMaterial {
        var material = UnlitMaterial(color: color)
        material.blending = .transparent(opacity: .init(scale: 1, texture: .init(glowTexture)))
        return material
    }

    /// opacity 小于 1 的航线需要减淡：有 fadedBase 时与它混合成不透明的颜色，否则使用半透明。
    static func routes(_ mesh: GlobeTubeMesh, color: UIColor, opacity: Float, fadedBase: UIColor?) -> ModelEntity {
        var material = UnlitMaterial(color: color)
        if opacity < 1 {
            if let fadedBase {
                material = UnlitMaterial(color: mix(color, into: fadedBase, amount: CGFloat(opacity)))
            } else {
                material.blending = .transparent(opacity: .init(floatLiteral: opacity))
            }
        }
        return ModelEntity(
            mesh: makeMesh(positions: mesh.positions, normals: mesh.normals, triangles: mesh.triangles),
            materials: [material]
        )
    }

    /// 机场或车站：贴近地面的圆点，尺寸单位为 pt，由地球视图按缩放比例换算。
    static func stop(direction: SIMD3<Double>, color: UIColor) -> Entity {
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

    /// 到过的位置，全部圆点合成一个模型。
    static func places(_ mesh: GlobeDiscMesh, color: UIColor) -> ModelEntity {
        ModelEntity(
            mesh: makeMesh(positions: mesh.positions, normals: mesh.normals, triangles: mesh.triangles),
            materials: [UnlitMaterial(color: color)]
        )
    }

    /// 沿选中航线移动的亮点，尺寸单位为 pt。
    static func movingDot() -> ModelEntity { ModelEntity(mesh: .generateSphere(radius: 3.5)) }

    private static func mix(_ color: UIColor, into base: UIColor, amount: CGFloat) -> UIColor {
        var (r1, g1, b1) = (CGFloat.zero, CGFloat.zero, CGFloat.zero)
        var (r2, g2, b2) = (CGFloat.zero, CGFloat.zero, CGFloat.zero)
        color.getRed(&r1, green: &g1, blue: &b1, alpha: nil)
        base.getRed(&r2, green: &g2, blue: &b2, alpha: nil)
        return UIColor(
            red: r2 + (r1 - r2) * amount, green: g2 + (g1 - g2) * amount, blue: b2 + (b1 - b2) * amount, alpha: 1
        )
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

    private static func makeGlowTexture() -> TextureResource {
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
