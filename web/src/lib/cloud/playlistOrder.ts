import type { SharedItem } from '../library/shared'

export function positionsAfterMove(items: SharedItem[], itemID: string, afterID: string | null) {
  const order = items.slice().sort((a, b) => {
    const aPosition = a.position ?? Infinity
    const bPosition = b.position ?? Infinity
    return aPosition - bPosition || a.addedAt - b.addedAt || (a.id < b.id ? -1 : 1)
  })
  const from = order.findIndex(item => item.id === itemID)
  const anchor = afterID === null ? -1 : order.findIndex(item => item.id === afterID)
  if (from < 0 || (afterID !== null && anchor < 0) || from === anchor) {
    throw new Error('The playlist changed in iCloud. Review it and try again.')
  }
  if (anchor + 1 === from) return []
  const [moving] = order.splice(from, 1)
  const to = anchor + Number(anchor < from)
  const previous = order[to - 1]
  const next = order[to]
  const low = previous?.position
  const high = next?.position
  const position = low !== undefined && high !== undefined ? low / 2 + high / 2
    : low !== undefined ? low + 1 : high !== undefined ? high - 1 : 1
  if ((!previous || low !== undefined) && Number.isFinite(position)
    && (low === undefined || low < position) && (high === undefined || position < high)) {
    return [{ id: itemID, position }]
  }

  order.splice(to, 0, moving)
  const lastPositioned = order.findLastIndex(item => item.position !== undefined)
  return order.slice(0, Math.max(to, lastPositioned) + 1).flatMap((item, index) =>
    item.position === index + 1 ? [] : [{ id: item.id, position: index + 1 }])
}
