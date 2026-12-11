import React from 'react'
import { formatLocalTime } from '../utils/transportGeometry'

const MODE_LABEL = { FLIGHT: '飞行', TRAIN: '火车' }

/** 只读的飞行和火车列表，时间显示出发地和到达地的当地时间。 */
export default function TransportLegList({ legs }) {
  return (
    <ul className="divide-y divide-gray-100">
      {legs.map((leg) => {
        const details = [
          leg.carrier, leg.cabinClass, leg.seatNumber, leg.aircraftType,
          leg.price != null ? `${leg.currency} ${leg.price}` : null,
        ].filter(Boolean)
        return (
          <li key={leg.uuid} className="py-3 text-sm">
            <p className="font-medium text-gray-900">
              {leg.departurePlace} → {leg.arrivalPlace}
              <span className="ml-2 text-xs font-normal text-gray-400">
                {[MODE_LABEL[leg.mode], leg.serviceNumber].filter(Boolean).join(' ')}
              </span>
            </p>
            <p className="mt-1 text-xs text-gray-500">
              {formatLocalTime(leg.departureAt, leg.departureUtcOffsetMinutes)} 出发 · {formatLocalTime(leg.arrivalAt, leg.arrivalUtcOffsetMinutes)} 到达（当地时间）
            </p>
            {details.length > 0 && <p className="mt-1 text-xs text-gray-400">{details.join(' · ')}</p>}
            {leg.notes && <p className="mt-1 whitespace-pre-line text-xs text-gray-400">{leg.notes}</p>}
          </li>
        )
      })}
    </ul>
  )
}
