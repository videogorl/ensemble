import { editActions, visibleActions, type ActionEdit } from '../cloud/actions'
import type { AccentColor, Cloud, CloudState, PinCommand, SharedPlaylistEdit, StatsPeriod } from '../contract'
import { editPins, visiblePins } from '../cloud/pins'
import { plexAccounts, type SampleLibrary } from './library'
import type { Scenario } from './scenario'
import { Store, wait } from './store'

const accentKey = 'ensemble.sample.accent'
const actionsKey = 'ensemble.sample.actions'
const pinsKey = 'ensemble.sample.pins'

export class SampleCloud extends Store<CloudState> implements Cloud {
  #library: SampleLibrary

  constructor(library: SampleLibrary, scenario: Scenario) {
    super({
      phase: scenario === 'signedOut' ? 'signedOut' : 'signedIn',
      signInRequired: scenario === 'signedOut',
      accountKey: 'sample',
      knownPlexAccounts: scenario === 'signedOut' ? [] : plexAccounts,
      actions: visibleActions(localStorage.getItem(actionsKey) ?? undefined),
      pins: scenario === 'signedOut' ? [] : visiblePins(localStorage.getItem(pinsKey) ?? undefined),
      accent: (localStorage.getItem(accentKey) as AccentColor | null) ?? 'blue',
    })
    this.#library = library
  }

  async listeningClearedAt() { return undefined }

  listeningStats(period: StatsPeriod) { return this.#library.recordedStats(this.#library.sampleHistory(), period) }

  listeningInsights(period: StatsPeriod) { return this.#library.recordedInsights(this.#library.sampleHistory(), period) }

  async signIn() {
    this.set({ ...this.state, phase: 'opening' })
    await wait(900)
    this.set({ ...this.state, phase: 'signedIn', signInRequired: false, knownPlexAccounts: plexAccounts })
  }

  async signOut() {
    this.set({ ...this.state, phase: 'signedOut', signInRequired: true, knownPlexAccounts: [] })
  }

  async setAccent(accent: AccentColor) {
    localStorage.setItem(accentKey, accent)
    this.set({ ...this.state, accent })
  }

  async editActions(edit: ActionEdit) {
    const payload = editActions(localStorage.getItem(actionsKey) ?? undefined, edit)
    localStorage.setItem(actionsKey, payload)
    this.set({ ...this.state, actions: visibleActions(payload) })
  }

  async editPins(command: PinCommand) {
    const payload = editPins(localStorage.getItem(pinsKey) ?? '[]', command, Date.now())
    localStorage.setItem(pinsKey, payload)
    this.set({ ...this.state, pins: visiblePins(payload) })
  }

  async openShareLink(url: string) {
    await wait(700)
    if (!url.includes('icloud.com')) throw new Error('Not a share link')
    return { playlistID: 'playlist-1' }
  }

  async createSharedPlaylist(title: string) {
    await wait(150)
    return this.#library.createSharedPlaylist(title)
  }

  async editSharedPlaylist(id: string, command: SharedPlaylistEdit) {
    await wait(150)
    this.#library.editSharedPlaylist(id, command)
  }

  async addToSharedPlaylist(playlistID: string, trackIDs: string[]) {
    await wait(150)
    this.#library.updatePlaylist(playlistID, { add: trackIDs })
  }

  async removeFromSharedPlaylist(playlistID: string, entryIDs: string[]) {
    await wait(150)
    this.#library.updatePlaylist(playlistID, { remove: entryIDs })
  }
}
