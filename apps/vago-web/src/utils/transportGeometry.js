import { distanceMeters, isRenderableCoordinate } from './footprintGeometry.js'

const MAX_MEASURED_DISTANCE_METERS = 5000
// 飞机和高铁上的定位误差较大，但这里的线跨越几十到几千公里，误差 1 公里以内仍可使用。
const MAX_ACCURACY_METERS = 1000
const MERGE_VISIT_DISTANCE_METERS = 30
const CURVE_STEPS = 64

const timeMillis = (value) => new Date(value).getTime()
const radians = (degrees) => degrees * Math.PI / 180
const degrees = (value) => value * 180 / Math.PI

function endpoint(latitude, longitude) {
  return latitude == null || longitude == null ? null : { latitude, longitude }
}

/** 两点之间的地球表面最短路线；跨越 180° 经线时经度连续增减，避免线条横穿整张地图。 */
export function greatCirclePoints(from, to) {
  const vector = ({ latitude, longitude }) => [
    Math.cos(radians(latitude)) * Math.cos(radians(longitude)),
    Math.cos(radians(latitude)) * Math.sin(radians(longitude)),
    Math.sin(radians(latitude)),
  ]
  const start = vector(from)
  const end = vector(to)
  const angle = Math.acos(Math.min(1, Math.max(-1, start.reduce((sum, value, index) => sum + value * end[index], 0))))
  // 如果两点重合或正好在地球两侧，没有唯一的最短路线，直接连接。
  if (Math.sin(angle) < 1e-6) return [from, to]

  let previousLongitude = from.longitude
  return Array.from({ length: CURVE_STEPS + 1 }, (_, step) => {
    const ratio = step / CURVE_STEPS
    const startWeight = Math.sin((1 - ratio) * angle) / Math.sin(angle)
    const endWeight = Math.sin(ratio * angle) / Math.sin(angle)
    const [x, y, z] = start.map((value, index) => value * startWeight + end[index] * endWeight)
    let longitude = degrees(Math.atan2(y, x))
    longitude += Math.round((previousLongitude - longitude) / 360) * 360
    previousLongitude = longitude
    return { latitude: degrees(Math.atan2(z, Math.hypot(x, y))), longitude }
  })
}

function buildRoute(leg, footprints) {
  const points = footprints
    .filter((point) => isRenderableCoordinate(point) && (point.accuracyM ?? 0) <= MAX_ACCURACY_METERS)
    .sort((left, right) => timeMillis(left.occurredAt) - timeMillis(right.occurredAt))
  const departure = endpoint(leg.departureLatitude, leg.departureLongitude)
  const arrival = endpoint(leg.arrivalLatitude, leg.arrivalLongitude)
  const inferred = []
  const measured = []
  let current = []
  for (const point of points) {
    const previous = current[current.length - 1]
    if (previous && distanceMeters(previous, point) > MAX_MEASURED_DISTANCE_METERS) {
      inferred.push([previous, point])
      measured.push(current)
      current = []
    }
    current.push(point)
  }
  measured.push(current)

  // 机场和车站坐标不是 GPS 记录，只用虚线连接；如果 GPS 已经到达附近，不再多画一小段。
  if (points.length) {
    const last = points[points.length - 1]
    if (departure && distanceMeters(departure, points[0]) > MAX_MEASURED_DISTANCE_METERS) inferred.push([departure, points[0]])
    if (arrival && distanceMeters(last, arrival) > MAX_MEASURED_DISTANCE_METERS) inferred.push([last, arrival])
  } else if (departure && arrival) {
    inferred.push([departure, arrival])
  }
  return {
    leg,
    measuredLines: measured.filter((line) => line.length > 1),
    inferredLines: leg.mode === 'FLIGHT' ? inferred.map(([from, to]) => greatCirclePoints(from, to)) : inferred,
  }
}

/** 把乘坐飞机、火车期间的 GPS 点交给交通线；其余点按普通足迹画线，到访不参与画线。 */
export function buildTransportRoutes(footprints, legs) {
  const pointsByLeg = new Map(legs.map((leg) => [leg.uuid, []]))
  const routeFootprints = []
  for (const point of footprints) {
    if (point.footprintType === 'VISIT') continue
    const time = timeMillis(point.occurredAt)
    const leg = point.footprintType === 'AUTO_GPS'
      ? legs.find((item) => timeMillis(item.departureAt) <= time && time <= timeMillis(item.arrivalAt))
      : null
    if (leg) pointsByLeg.get(leg.uuid).push(point)
    else routeFootprints.push(point)
  }
  return { routes: legs.map((leg) => buildRoute(leg, pointsByLeg.get(leg.uuid))), routeFootprints }
}

/** 相距 30 米内的多次到访合并成一个标记，按到达时间排列。 */
export function mergeVisits(footprints) {
  const groups = []
  const visits = footprints
    .filter((point) => point.footprintType === 'VISIT' && isRenderableCoordinate(point))
    .sort((left, right) => timeMillis(left.occurredAt) - timeMillis(right.occurredAt))
  for (const visit of visits) {
    const group = groups.find(([first]) => distanceMeters(first, visit) < MERGE_VISIT_DISTANCE_METERS)
    if (group) group.push(visit)
    else groups.push([visit])
  }
  return groups
}

/** 按记录中的时差显示当地时间，不使用浏览器所在时区。 */
export function formatLocalTime(value, offsetMinutes) {
  return new Intl.DateTimeFormat('zh-CN', {
    month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'UTC',
  }).format(new Date(timeMillis(value) + offsetMinutes * 60 * 1000))
}
