import type { AccentColor, Cloud, CloudState } from '../contract'
import type { BrowserLibrary, LibraryPreferences } from '../library/preferences'
import { authControls, configuration, loadCloudKit } from './auth'
import { accountCache, readLocal, saveLocal } from './cache'
import { PlaylistSync, personalKey } from './playlists'
import { SettingsSync, accentColor, names } from './settings'
import type { Resolve } from './settings'
import { code, opaqueKey } from './transport'
import type { Container, User } from './transport'

const browserAccentKey = 'ensemble.accent'
const restoredAccentKey = 'ensemble.icloud.accent'

interface Account {
  owner: string
  scope: string
  queue: Promise<unknown>
  editVersion: number
  accentVersion: number
  settings: SettingsSync
  playlists: PlaylistSync
  save(): void
}

export function createCloud(library: BrowserLibrary): Cloud {
  const config = configuration(import.meta.env)
  const restoreKey = config && `ensemble.icloud.restore.${config.containerIdentifier}.${config.environment}`
  const restoring = restoreKey ? readLocal(restoreKey) === 'yes' : false
  let browserAccent = accentColor(readLocal(browserAccentKey)) ?? 'blue'
  let state: CloudState = {
    phase: !config ? 'unavailable' : restoring ? 'opening' : 'signedOut',
    accent: restoring ? accentColor(readLocal(restoredAccentKey)) ?? browserAccent : browserAccent,
  }
  const subscribers = new Set<(value: CloudState) => void>()
  const cache = accountCache()
  let controls: ReturnType<typeof authControls> | undefined
  let container: Container | undefined
  let initialization: Promise<void> | undefined
  let authAttempt: { promise: Promise<void>; finish(error?: Error): void } | undefined
  let account: Account | undefined
  let adoption: { owner: string; task: Promise<void> } | undefined
  let epoch = 0

  function publish(patch: Partial<CloudState>) {
    state = { ...state, ...patch }
    for (const subscriber of subscribers) subscriber(state)
  }

  function requireAccount() {
    if (!account) throw new Error('Sign in to iCloud first.')
    return account
  }

  function current(active: Account) {
    if (active !== account) throw new Error('The iCloud account changed.')
  }

  async function confirm(active: Account) {
    current(active)
    const user = await container!.fetchCurrentUserIdentity()
    current(active)
    if (user?.userRecordName !== active.owner) {
      if (user?.userRecordName) void useIdentity(user).catch(authFailed)
      else leaveAccount()
      throw new Error('The iCloud account changed.')
    }
  }

  function enqueue<T>(active: Account, operation: () => Promise<T>): Promise<T> {
    const result = active.queue.then(() => {
      current(active)
      return operation()
    })
    active.queue = result.catch(() => {})
    return result
  }

  async function showAccount(active: Account, editedThrough: number, accentThrough: number) {
    const projection = await active.settings.projection()
    current(active)
    const playlists = Object.values(active.playlists.cache).map(list => {
      const { id, title, canEdit, items } = list
      const entry = projection.personal?.[personalKey(list)]
      return {
        id, title, canEdit, items, favorite: entry ? entry.rating >= 8 : undefined,
        lastPlayedAt: entry?.lastPlayed === undefined ? undefined : entry.lastPlayed + 978307200,
      }
    })
    await library.cloud.apply(active.scope, projection.preferences, playlists, editedThrough)
    current(active)
    if (active.accentVersion === accentThrough) {
      const accent = projection.accent ?? browserAccent
      saveLocal(restoredAccentKey, accent)
      publish({ accent })
    }
  }

  async function refresh(active: Account) {
    const editVersion = active.editVersion
    const accentVersion = active.accentVersion
    await confirm(active)
    const [settings, playlists] = await Promise.allSettled([
      active.settings.fetch().then(() => active.settings.flush()),
      active.playlists.refresh(),
    ])
    await showAccount(active, editVersion, accentVersion)
    if (settings.status === 'rejected' || playlists.status === 'rejected' || !playlists.value.complete) {
      throw new Error('Some iCloud content couldn’t refresh.')
    }
    publish({ problem: undefined })
  }

  function leaveAccount() {
    const previous = account
    epoch++
    adoption = undefined
    account = undefined
    if (previous) {
      previous.settings.cache.pending = {}
      previous.save()
    }
    if (restoreKey) saveLocal(restoreKey)
    saveLocal(restoredAccentKey)
    void library.cloud.activate().catch(() => {})
    if (config) publish({ phase: 'signedOut', accent: browserAccent, problem: undefined })
  }

  function useIdentity(user: User) {
    if (!user?.userRecordName) return Promise.reject(new Error('iCloud sign-in could not be confirmed.'))
    if (adoption?.owner === user.userRecordName) return adoption.task
    if (account?.owner === user.userRecordName) return Promise.resolve()
    const initialAccent = state.accent
    const hasPreviousAccount = !!account || !!adoption
    leaveAccount()
    const ticket = epoch
    publish({ phase: 'opening', accent: hasPreviousAccount ? browserAccent : initialAccent })
    const task = (async () => {
      const owner = user.userRecordName
      const key = await opaqueKey(config!.containerIdentifier, config!.environment, owner)
      const stored = await cache.read(key)
      if (ticket !== epoch) return
      const scope = crypto.randomUUID()
      const save = () => { void cache.save(key, stored) }
      const onChange = () => { if (active === account) save() }
      const active: Account = {
        owner, scope, queue: Promise.resolve(), editVersion: 0, accentVersion: 0, save,
        settings: new SettingsSync(
          container!.privateCloudDatabase, stored.settings,
          changes => library.cloud.settings<Awaited<ReturnType<Resolve>>>(scope, changes),
          () => confirm(active), onChange,
        ),
        playlists: new PlaylistSync(container!, owner, stored.playlists, () => confirm(active), onChange),
      }
      account = active
      await library.cloud.activate(scope)
      await enqueue(active, () => showAccount(active, 0, 0))
      current(active)
      saveLocal(restoreKey!, 'yes')
      publish({ phase: 'signedIn', problem: undefined })
      finishAuth()
      void enqueue(active, () => refresh(active)).catch(() => syncFailed(active))
    })()
    adoption = { owner: user.userRecordName, task }
    void task.finally(() => { if (adoption?.task === task) adoption = undefined }).catch(() => {})
    return task
  }

  function finishAuth(error?: Error) {
    const attempt = authAttempt
    authAttempt = undefined
    attempt?.finish(error)
    controls?.close()
  }

  function authFailed() {
    leaveAccount()
    const error = new Error('iCloud sign-in couldn’t finish. Try again.')
    publish({ problem: error.message })
    finishAuth(error)
  }

  function syncFailed(active: Account) {
    if (active === account) publish({ problem: 'Some iCloud content is waiting to sync.' })
  }

  function watchSignIn(sdk: Container) {
    void sdk.whenUserSignsIn().then(user => {
      watchSignIn(sdk)
      return useIdentity(user)
    }, () => {
      watchSignIn(sdk)
      authFailed()
    }).catch(authFailed)
  }

  function watchSignOut(sdk: Container) {
    void sdk.whenUserSignsOut().then(() => {
      watchSignOut(sdk)
      leaveAccount()
      return sdk.setUpAuth().then(() => controls?.ready())
    }).catch(authFailed)
  }

  function initialize() {
    if (!config) return Promise.resolve()
    if (initialization) return initialization
    if (!controls) {
      controls = authControls()
      controls.onClose(() => {
        if (!authAttempt) return
        finishAuth(new Error('iCloud sign-in was canceled.'))
        initialization = undefined
        void initialize().catch(authFailed)
      })
    }
    initialization = (async () => {
      if (!container) {
        container = await loadCloudKit(config, controls!)
        watchSignIn(container)
        watchSignOut(container)
      }
      const user = await container.setUpAuth()
      if (user) await useIdentity(user)
      else if (!account && !adoption) {
        if (restoreKey) saveLocal(restoreKey)
        saveLocal(restoredAccentKey)
        controls!.ready()
        publish({ phase: 'signedOut', accent: browserAccent, problem: undefined })
      }
    })().catch(error => {
      initialization = undefined
      throw error
    })
    return initialization
  }

  async function syncEdit(active: Account, edit: () => Promise<void>, editVersion: number, accentVersion: number) {
    await edit()
    try {
      await confirm(active)
      await active.settings.fetch()
      await active.settings.flush()
      current(active)
      publish({ problem: undefined })
    } finally {
      await showAccount(active, editVersion, accentVersion)
    }
  }

  if (config) {
    library.cloud.subscribeEdits((scope, delta: LibraryPreferences, editVersion: number) => {
      const active = account
      if (!active || active.scope !== scope) return
      active.editVersion = editVersion
      const accentVersion = active.accentVersion
      void enqueue(active, () => syncEdit(active, () => active.settings.addLibraryEdit(delta), editVersion, accentVersion))
        .catch(() => syncFailed(active))
    })
    window.addEventListener('focus', () => {
      const active = account
      if (!active) return
      void enqueue(active, () => refresh(active)).catch(error => {
        if (active === account && code(error) === 'AUTHENTICATION_REQUIRED') leaveAccount()
        else syncFailed(active)
      })
    })
    if (restoring) void initialize().catch(authFailed)
  }

  return {
    get state() { return state },
    subscribe(listener) {
      subscribers.add(listener)
      listener(state)
      return () => { subscribers.delete(listener) }
    },
    signIn() {
      if (!config) return Promise.reject(new Error('iCloud is unavailable here.'))
      if (account) return Promise.resolve()
      if (authAttempt) return authAttempt.promise
      let finish!: (error?: Error) => void
      const promise = new Promise<void>((resolve, reject) => { finish = error => error ? reject(error) : resolve() })
      authAttempt = { promise, finish }
      const button = controls?.button
      void initialize().catch(authFailed)
      controls!.show()
      button?.click()
      return promise
    },
    async signOut() {
      finishAuth(new Error('iCloud signed out.'))
      leaveAccount()
      try { container?.signOut() } catch { throw new Error('iCloud couldn’t sign out. Try again.') }
    },
    async setAccent(accent: AccentColor) {
      if (!accentColor(accent) || state.accent === accent) return
      const active = account
      publish({ accent })
      if (!active) {
        browserAccent = accent
        saveLocal(browserAccentKey, accent)
        return
      }
      saveLocal(restoredAccentKey, accent)
      const editVersion = active.editVersion
      const accentVersion = ++active.accentVersion
      const edit = { [names.accent]: { payload: accent, modifiedAt: Date.now() } }
      await enqueue(active, () => syncEdit(active, () => active.settings.addEdit(edit), editVersion, accentVersion))
        .catch(() => { syncFailed(active); throw new Error('Your accent is saved here and waiting for iCloud.') })
    },
    async openShareLink(url) {
      const active = requireAccount()
      return enqueue(active, async () => {
        try {
          const playlistID = await active.playlists.openShareLink(url)
          return { playlistID }
        } finally {
          await showAccount(active, 0, 0)
        }
      })
    },
    async addToSharedPlaylist(id, tracks) {
      const active = requireAccount()
      return enqueue(active, async () => {
        try {
          await active.playlists.add(id, await library.cloud.songs(tracks))
        } catch {
          throw new Error('iCloud couldn’t add the selected songs. Check the playlist and try again.')
        } finally {
          await showAccount(active, 0, 0)
        }
      })
    },
    async removeFromSharedPlaylist(id, entries) {
      const active = requireAccount()
      return enqueue(active, async () => {
        try {
          await active.playlists.remove(id, entries)
        } catch {
          throw new Error('iCloud couldn’t remove the selected entries. Check the playlist and try again.')
        } finally {
          await showAccount(active, 0, 0)
        }
      })
    },
  }
}
