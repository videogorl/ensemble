export const actionNames = {
  airPlay: 'AirPlay…',
  favorite: 'Favorite',
  addToPlaylist: 'Add to Playlist…',
  addToRecentPlaylist: 'Add to Recent Playlist',
  goToAlbum: 'Go to Album',
  goToArtist: 'Go to Artist',
  shareEnsembleLink: 'Share Ensemble Link…',
  shareLink: 'Share Song Details…',
  info: 'Info',
  customize: 'Customize…',
}

export type Action = keyof typeof actionNames
export type ActionEdit = { index: number; action: Action | null } | 'reset'
export const isAction = (value: string): value is Action => Object.hasOwn(actionNames, value)
const replacedByReset = (id: string | null) => id === null || isAction(id) || id === 'shareAudioFile' || id === 'addToLibrary'
const defaults = ['airPlay', 'favorite', 'info'] as const

function layout(payload?: string) {
  if (payload === undefined) return { slots: [...defaults, null] }
  try {
    const value = JSON.parse(payload)
    if (Array.isArray(value?.slots) && value.slots.every((id: unknown) => id === null || typeof id === 'string')) {
      return value as { slots: (string | null)[] }
    }
  } catch {}
}

export function visibleActions(payload?: string) {
  const slots: readonly (string | null)[] = layout(payload)?.slots ?? defaults
  return defaults.map((_, index) => {
    const action = slots[index]
    return action && slots.indexOf(action) === index ? action : null
  })
}

export function editActions(payload: string | undefined, edit: ActionEdit) {
  const current = layout(payload)
  if (!current) throw new Error('iCloud returned unreadable Now Playing buttons. Your buttons were not changed.')
  const { slots } = current
  while (slots.length < 4) slots.push(null)
  const editable = (index: number) => slots[index] === null || isAction(slots[index])
  if (edit === 'reset') {
    defaults.forEach((action, index) => {
      if (replacedByReset(slots[index])) slots[index] = action
    })
  } else {
    const { index, action } = edit
    if (!Number.isInteger(index) || index < 0 || index >= defaults.length || !editable(index)) {
      throw new Error('This button changed on another device. Refresh and try again.')
    }
    const previous = action === null ? -1 : slots.indexOf(action)
    if (previous >= 0 && previous < defaults.length) slots[previous] = slots[index]
    slots[index] = action
  }
  return JSON.stringify(current)
}
