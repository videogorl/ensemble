import type { PinCommand, PinnedItem } from '../contract'
import { pinIdentity } from '../library/pins'

function isPin(value: unknown): value is PinnedItem {
  if (typeof value !== 'object' || !value) return false
  const pin = value as Partial<PinnedItem>
  return typeof pin.id === 'string' && typeof pin.sourceCompositeKey === 'string'
    && (pin.type === 'album' || pin.type === 'artist' || pin.type === 'playlist')
    && typeof pin.title === 'string' && Number.isFinite(pin.pinnedDate)
}

function payloadEntries(payload: string): PinnedItem[] {
  try {
    const entries: unknown = JSON.parse(payload)
    if (Array.isArray(entries) && entries.every(isPin)) return entries
  } catch {}
  throw new Error('iCloud returned an unreadable pins list. Your pins were not changed.')
}

export function readablePins(payload: string) {
  try { payloadEntries(payload); return true } catch { return false }
}

export function visiblePins(payload?: string) {
  if (payload === undefined) return []
  try { return payloadEntries(payload) } catch { return [] }
}

export function editPins(payload: string, command: PinCommand, now: number): string {
  const entries = payloadEntries(payload)
  if (command.kind === 'pin') {
    const existing = new Set(entries.map(pinIdentity))
    for (const target of command.targets) {
      const id = pinIdentity(target)
      if (existing.has(id)) continue
      existing.add(id)
      const pin = { ...target, pinnedDate: now / 1000 - 978307200 }
      if (!isPin(pin)) throw new Error('This item could not be pinned.')
      entries.push(pin)
    }
  } else if (command.kind === 'unpin') {
    const removing = new Set(command.ids)
    return JSON.stringify(entries.filter(entry => !removing.has(pinIdentity(entry))))
  } else {
    const ids = new Set(command.ids)
    const positions = new Map(command.ids.map((id, index) => [id, index]))
    const ordered = entries.filter(pin => ids.has(pinIdentity(pin)))
      .sort((a, b) => positions.get(pinIdentity(a))! - positions.get(pinIdentity(b))!)
    let index = 0
    return JSON.stringify(entries.map(entry => ids.has(pinIdentity(entry)) ? ordered[index++] : entry))
  }
  return JSON.stringify(entries)
}
