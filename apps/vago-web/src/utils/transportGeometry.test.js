import assert from 'node:assert/strict'
import test from 'node:test'
import { isSingleFastPoint } from './footprintGeometry.js'
import { buildTransportRoutes, formatLocalTime, greatCirclePoints, mergeVisits } from './transportGeometry.js'

const at = (minute) => new Date(Date.UTC(2026, 8, 28, 8, minute)).toISOString()

function footprint(uuid, minute, fields = {}) {
  return {
    uuid, clientEventUuid: uuid, footprintType: 'AUTO_GPS', latitude: 1.3, longitude: 103.8,
    accuracyM: 8, speedMps: 1, trackingSegmentUuid: null, occurredAt: at(minute), ...fields,
  }
}

const flight = {
  uuid: 'leg', mode: 'FLIGHT', departureLatitude: 31.14, departureLongitude: 121.8,
  arrivalLatitude: 1.36, arrivalLongitude: 103.99, departureAt: at(0), arrivalAt: at(50),
}

test('飞行期间的 GPS 点交给交通线，到访不参与画线，打卡保留', () => {
  const { routes, routeFootprints } = buildTransportRoutes([
    footprint('in', 10), footprint('out', 55), footprint('visit', 56, { footprintType: 'VISIT' }),
    footprint('checkin', 20, { footprintType: 'MANUAL_CHECKIN' }),
  ], [flight])
  assert.deepEqual(routeFootprints.map((item) => item.uuid), ['out', 'checkin'])
  assert.ok(routes[0].inferredLines.length > 0)
})

test('没有 GPS 记录时连接两端，缺少坐标时不画线', () => {
  assert.equal(buildTransportRoutes([], [flight]).routes[0].inferredLines.length, 1)
  const unknown = { ...flight, arrivalLatitude: null, arrivalLongitude: null }
  assert.equal(buildTransportRoutes([], [unknown]).routes[0].inferredLines.length, 0)
})

test('跨越 180° 经线的航线经度连续', () => {
  const points = greatCirclePoints({ latitude: 35.8, longitude: 140.4 }, { latitude: 37.6, longitude: -122.4 })
  for (let index = 1; index < points.length; index += 1) {
    assert.ok(Math.abs(points[index].longitude - points[index - 1].longitude) < 10)
  }
  assert.ok(Math.abs(points.at(-1).longitude - 237.6) < 0.01)
})

test('同一地点的多次到访合并，时间按记录中的时差显示', () => {
  const visits = [footprint('b', 30, { footprintType: 'VISIT' }), footprint('a', 10, { footprintType: 'VISIT' })]
  assert.deepEqual(mergeVisits(visits).map((group) => group.map((item) => item.uuid)), [['a', 'b']])
  assert.match(formatLocalTime(at(0), 480), /16:00/)
})

test('识别只有一个点且速度超过 198 km/h 的片段', () => {
  assert.equal(isSingleFastPoint([footprint('fast', 0, { speedMps: 230 })]), true)
  assert.equal(isSingleFastPoint([footprint('slow', 0)]), false)
  assert.equal(isSingleFastPoint([footprint('a', 0, { speedMps: 230 }), footprint('b', 1)]), false)
})
