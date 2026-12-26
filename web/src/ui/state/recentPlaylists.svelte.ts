import { online } from 'svelte/reactivity/window'
import type { PlaylistRow } from '../../lib/contract'
import { readStored, store } from './stored'

interface Targets {
  scope?: string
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

  remember(scope: string | undefined, id: string, server?: string) {
    const servers = this.#targets.scope === scope ? this.#targets.servers : {}
    this.#targets = server ? { scope, servers: { ...servers, [server]: id } } : { scope, servers, shared: id }
    store(key, this.#targets)
  }

  target(scope: string | undefined, playlists: PlaylistRow[], server: string | undefined, signedIn: boolean) {
    if (this.#targets.scope !== scope) return
    if (signedIn && online.current && this.#targets.shared) {
      const shared = playlists.find(row => row.kind === 'shared' && row.id === this.#targets.shared)
      if (shared) return shared
    }
    const id = server && this.#targets.servers?.[server]
    if (id) return playlists.find(row => row.plexCopies?.some(copy =>
      copy.serverKey === server && copy.id === id && copy.canEdit))
  }
}
