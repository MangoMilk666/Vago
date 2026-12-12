import argparse
import json
import math
from pathlib import Path

import mapbox_earcut
import numpy
import shapely
from pxr import Usd, UsdGeom, UsdUtils
from shapely.geometry import shape

'''
把 Natural Earth 的陆地和湖泊轮廓换算成球面网格 land.usdz，供 iOS 的地球使用。
只在更换地图数据时运行，用法见 apps/vago-ios/README.md。
'''

# 按 1 度切开后，三角形中心比球面低不到 0.0001，放大到最近时也看不出折角和缝隙。
CELL_DEGREES = 1
LAND_RADIUS = 1.001


def read_polygons(path: Path) -> list[shapely.Polygon]:
    features = json.loads(path.read_text())["features"]
    geometries = [shapely.make_valid(shape(feature["geometry"])) for feature in features]
    return polygons_in(shapely.union_all(geometries))


def polygons_in(geometry: shapely.Geometry) -> list[shapely.Polygon]:
    # 切割后可能夹带线和点，它们没有面积，不需要画。
    return [part for part in shapely.get_parts(geometry) if part.geom_type == "Polygon" and part.area > 1e-9]


def split_into_cells(geometry: shapely.Geometry, west: int, south: int, width: int, height: int):
    """逐次对半切开，最终每块都在一个 1 度的格子内。"""
    clipped = shapely.clip_by_rect(geometry, west, south, west + width, south + height)
    if clipped.is_empty:
        return
    # 如果已经切到一个格子，直接输出。
    if width <= CELL_DEGREES and height <= CELL_DEGREES:
        yield from (polygon for part in shapely.get_parts(clipped) for polygon in polygons_in(part))
        return
    # 如果宽度不小于高度，左右切开；否则上下切开。
    if width >= height:
        half = width // 2
        yield from split_into_cells(clipped, west, south, half, height)
        yield from split_into_cells(clipped, west + half, south, width - half, height)
    else:
        half = height // 2
        yield from split_into_cells(clipped, west, south, width, half)
        yield from split_into_cells(clipped, west, south + half, width, height - half)


def sphere_direction(longitude: float, latitude: float) -> tuple[float, float, float]:
    """y 轴指向北极，经度 0 度在 +z，东经 90 度在 +x；App 中的 GlobePosition 使用相同规定。"""
    lon, lat = math.radians(longitude), math.radians(latitude)
    return math.cos(lat) * math.sin(lon), math.sin(lat), math.cos(lat) * math.cos(lon)


def triangulate(polygons) -> tuple[numpy.ndarray, numpy.ndarray]:
    indexes: dict[tuple[float, float], int] = {}
    directions: list[tuple[float, float, float]] = []
    triangles: list[tuple[int, int, int]] = []
    for polygon in polygons:
        # 外圈和内圈去掉重复的最后一点，按 mapbox_earcut 的要求依次排列。
        rings = [numpy.asarray(ring.coords)[:-1] for ring in (polygon.exterior, *polygon.interiors)]
        points = numpy.concatenate(rings)
        ends = numpy.cumsum([len(ring) for ring in rings]).astype(numpy.uint32)
        local = mapbox_earcut.triangulate_float64(points, ends).reshape(-1, 3)
        vertices = []
        for longitude, latitude in points:
            key = (round(float(longitude), 6), round(float(latitude), 6))
            if key not in indexes:
                indexes[key] = len(directions)
                directions.append(sphere_direction(*key))
            vertices.append(indexes[key])
        for a, b, c in local:
            (ax, ay), (bx, by), (cx, cy) = points[a], points[b], points[c]
            cross = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
            # 如果三点在一条线上，跳过；如果是顺时针，交换两点，让正面朝外。
            if abs(cross) < 1e-12:
                continue
            triangles.append((vertices[a], vertices[b], vertices[c]) if cross > 0 else (vertices[a], vertices[c], vertices[b]))
    return numpy.array(directions, dtype=numpy.float32), numpy.array(triangles, dtype=numpy.int32)


def write_usdz(directions: numpy.ndarray, triangles: numpy.ndarray, output: Path) -> None:
    layer_path = output.with_suffix(".usdc")
    stage = Usd.Stage.CreateNew(str(layer_path))
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    UsdGeom.SetStageMetersPerUnit(stage, 1.0)
    mesh = UsdGeom.Mesh.Define(stage, "/Land")
    stage.SetDefaultPrim(mesh.GetPrim())
    mesh.CreatePointsAttr(directions * LAND_RADIUS)
    mesh.CreateNormalsAttr(directions)
    mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
    mesh.CreateFaceVertexCountsAttr(numpy.full(len(triangles), 3, dtype=numpy.int32))
    mesh.CreateFaceVertexIndicesAttr(triangles.reshape(-1))
    mesh.CreateSubdivisionSchemeAttr(UsdGeom.Tokens.none)
    stage.GetRootLayer().Save()
    if not UsdUtils.CreateNewUsdzPackage(str(layer_path), str(output)):
        raise RuntimeError("无法生成 usdz 文件")
    layer_path.unlink()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("land", type=Path, help="陆地 GeoJSON")
    parser.add_argument("lakes", type=Path, help="湖泊 GeoJSON")
    parser.add_argument("output", type=Path, help="输出的 land.usdz")
    arguments = parser.parse_args()

    land = shapely.union_all(read_polygons(arguments.land))
    land = shapely.difference(land, shapely.union_all(read_polygons(arguments.lakes)))
    directions, triangles = triangulate(split_into_cells(land, -180, -90, 360, 180))
    write_usdz(directions, triangles, arguments.output)

    # 输出陆地面积占比，用来确认没有缺少或重复的部分；实际约为 29%。
    a, b, c = (directions[triangles[:, index]].astype(numpy.float64) for index in range(3))
    area = numpy.einsum("ij,ij->i", numpy.cross(b - a, c - a), a + b + c) / 6
    # 经纬度平面上的直线换到球面后会略微弯曲，海岸线上极细的三角形可能翻面，面积应接近 0。
    print(f"顶点 {len(directions)}，三角形 {len(triangles)}，翻面的三角形共占球面 {-area[area < 0].sum() / (4 * math.pi):.1e}")
    print(f"陆地占球面 {area.sum() / (4 * math.pi):.1%}，文件 {arguments.output.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
