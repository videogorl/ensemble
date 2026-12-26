import { online } from 'svelte/reactivity/window'
import type { CloudState, PlaylistRow } from '../../lib/contract'
import { readStored, store } from './stored'

interface Targets {
  accountKey?: string
  shared?: string
  servers: Record<string, string>
}

const key = 'ensemble.recentPlaylists'

export class RecentPlaylists {
  #targets = $state.raw(readStored<Targets>(key, { servers: {} }))

  clear() {
    this.#targets = { servers: {} }
    store(key, undefined)
  }

  remember({ phase, accountKey }: CloudState, id: string, server?: string) {
    if (phase === 'opening') return
    const servers = this.#targets.accountKey === accountKey ? this.#targets.servers : {}
    this.#targets = server ? { accountKey, servers: { ...servers, [server]: id } } : { accountKey, servers, shared: id }
    store(key, this.#targets)
  }

  target(cloud: CloudState, playlists: PlaylistRow[], server?: string) {
    if (this.#targets.accountKey !== cloud.accountKey) return
    if (cloud.phase === 'signedIn' && online.current && this.#targets.shared) {
      const shared = playlists.find(row => row.kind === 'shared' && row.id === this.#targets.shared)
      if (shared) return shared
    }
    const id = server && this.#targets.servers?.[server]
    if (id) return playlists.find(row => row.plexCopies?.some(copy =>
      copy.serverKey === server && copy.id === id && copy.canEdit))
  }
}
