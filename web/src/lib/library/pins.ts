import type { PinnedItem, PinTarget, ResolvedPin } from '../contract'

export const pinIdentity = ({ id, sourceCompositeKey }: PinTarget) =>
  sourceCompositeKey.trim() ? `${sourceCompositeKey.trim()}||${id}` : id

export function groupPins(pins: PinnedItem[], lookup: (pin: PinnedItem) => Omit<ResolvedPin, 'pins'> | undefined) {
  const groups = new Map<string, ResolvedPin>()
  for (const pin of pins) {
    const row = lookup(pin)
    if (!row) continue
    const key = JSON.stringify([row.type, row.routeID])
    const group = groups.get(key)
    if (group) group.pins.push(pinIdentity(pin))
    else groups.set(key, { ...row, pins: [pinIdentity(pin)] })
  }
  return [...groups.values()]
}
