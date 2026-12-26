import { visibleActions } from './actions'
import type { AccentColor, Cloud, CloudState, ListeningHistory } from '../contract'
import type { BrowserLibrary, LibraryPreferences } from '../library/preferences'
import { authControls, cloudOwnerStorageKey, configuration, loadCloudKit } from './auth'
import { accountCache, readLocal, saveLocal } from './cache'
import { listeningClearedAt, listeningHistory } from './listening'
import { PlaylistSync, personalKey } from './playlists'
import { SettingsSync, accentColor, names } from './settings'
import type { Resolve } from './settings'
import { AccountCheckError, code, opaqueKey } from './transport'
import type { Container, User } from './transport'

const browserAccentKey = 'ensemble.accent'
const restoredAccentKey = 'ensemble.icloud.accent'
const sessionEnded = 'Your iCloud session ended. Sign in again.'
const signedOut = 'iCloud signed out.'
const sessionRenewalMilliseconds = 10 * 60_000
const sessionRenewalDeadline = 60_000

interface Account {
  owner: string
  key: string
  scope: string
  queue: Promise<unknown>
  refreshing?: Promise<void>
  renewing?: boolean
  editVersion: number
  accentVersion: number
  settings: SettingsSync
  playlists: PlaylistSync
  adoptPending(): Promise<void>
}

export function createCloud(library: BrowserLibrary): Cloud {
  const config = configuration(import.meta.env)
  const restoreKey = config && `ensemble.icloud.restore.${config.containerIdentifier}.${config.environment}`
  const ownerKey = config && cloudOwnerStorageKey(config)
  let browserOwner = ownerKey && readLocal(ownerKey)
  const restoring = canRestore()
  let browserAccent = accentColor(readLocal(browserAccentKey)) ?? 'blue'
  let state: CloudState = {
    phase: !config ? 'unavailable' : restoring ? 'opening' : 'signedOut',
    signInRequired: !!config && !restoring,
    knownPlexAccounts: [],
    pins: [],
    actions: visibleActions(),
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

  function publish(patch: Partial<Omit<CloudState, 'signInRequired'>>) {
    state = { ...state, ...patch }
    state.signInRequired = !!config && !['signedIn', 'paused'].includes(state.phase) && !canRestore()
    for (const subscriber of subscribers) subscriber(state)
  }

  function canRestore() {
    return !!restoreKey && readLocal(restoreKey) === 'yes'
  }

  let listening: { active: Account; read: Promise<ListeningHistory> } | undefined

  function requireAccount() {
    if (!account) throw new Error('Sign in to iCloud first.')
    return account
  }

  function current(active: Account) {
    if (active !== account) throw new AccountCheckError('The iCloud account changed.')
  }

  async function confirm(active: Account) {
    current(active)
    const user = await container!.fetchCurrentUserIdentity().catch(error => {
      if (code(error) === 'AUTHENTICATION_REQUIRED' && active === account) sessionExpired()
      throw new AccountCheckError('iCloud could not confirm the account.')
    })
    current(active)
    if (user?.userRecordName !== active.owner) {
      if (user?.userRecordName) void useIdentity(user)
      else sessionExpired()
      throw new AccountCheckError('The iCloud account changed.')
    }
  }

  function readListening(active: Account) {
    if (listening?.active === active) return listening.read
    const read = listeningHistory(() => confirm(active), container!.privateCloudDatabase, () => clearBefore(active))
      .finally(() => { if (listening?.read === read) listening = undefined })
    listening = { active, read }
    return read
  }

  async function fromListening<Value>(use: (history: ListeningHistory) => Promise<Value>) {
    const active = requireAccount()
    const result = await use(await readListening(active))
    current(active)
    return result
  }

  async function clearBefore(active: Account) {
    const confirmed = await listeningClearedAt(() => confirm(active), container!.privateCloudDatabase)
    current(active)
    const cutoff = await cache.listeningCutoff(active.key, confirmed)
    current(active)
    return cutoff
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
    current(active)
    const projection = await active.settings.projection()
    current(active)
    const playlists = Object.values(active.playlists.cache).map(list => {
      const { id, title, canEdit, items, shared } = list
      const entry = projection.personal?.[personalKey(list)]
      return {
        id, title, canEdit, items, pinID: personalKey(list), access: shared ? 'participant' as const : 'owner' as const, favorite: entry ? entry.rating >= 8 : undefined,
        lastPlayedAt: entry?.lastPlayed === undefined ? undefined : entry.lastPlayed + 978307200,
      }
    })
    await library.cloud.apply(active.scope, projection.preferences, playlists, editedThrough)
    current(active)
    const { knownPlexAccounts, pins, actions } = projection
    if (active.accentVersion === accentThrough) {
      const accent = projection.accent ?? browserAccent
      saveLocal(restoredAccentKey, accent)
      publish({ accent, knownPlexAccounts, pins, actions })
    } else publish({ knownPlexAccounts, pins, actions })
  }

  async function editSetting(edit: (settings: SettingsSync) => Promise<void>) {
    const active = requireAccount()
    return enqueue(active, async () => {
      await edit(active.settings)
      await showAccount(active, active.editVersion, active.accentVersion)
    })
  }

  async function refresh(active: Account) {
    const editVersion = active.editVersion
    const accentVersion = active.accentVersion
    await confirm(active)
    await active.adoptPending()
    const [settings, playlists] = await Promise.allSettled([
      active.settings.fetch().then(() => active.settings.flush()),
      active.playlists.refresh(),
    ])
    await showAccount(active, editVersion, accentVersion)
    if (settings.status === 'rejected' || playlists.status === 'rejected' || !playlists.value.complete) {
      throw new Error('Some iCloud content couldn’t refresh.')
    }
    publish({ phase: 'signedIn', problem: undefined })
  }

  function leaveAccount() {
    epoch++
    adoption = undefined
    account = undefined
    saveLocal(restoredAccentKey)
    void library.cloud.activate().catch(() => {})
    if (config) publish({
      phase: 'signedOut', scope: undefined, accountKey: undefined, accent: browserAccent, problem: undefined,
      knownPlexAccounts: [], pins: [], actions: visibleActions(),
    })
  }

  function useIdentity(user: User) {
    if (!user?.userRecordName) {
      authFailed(epoch)
      return Promise.resolve()
    }
    if (adoption?.owner === user.userRecordName) return adoption.task
    if (account?.owner === user.userRecordName) {
      if (state.phase === 'paused') {
        publish({ phase: 'signedIn', problem: undefined })
        finishAuth()
        resume()
      }
      return Promise.resolve()
    }
    const initialAccent = state.accent
    const hasPreviousAccount = !!account || !!adoption
    leaveAccount()
    const ticket = epoch
    publish({ phase: 'opening', accent: hasPreviousAccount ? browserAccent : initialAccent })
    const task = (async () => {
      const owner = user.userRecordName
      const key = await opaqueKey(config!.containerIdentifier, config!.environment, owner)
      const { value: stored, save, adoptPending } = await cache.open(key, () => readLocal(ownerKey!) === key)
      if (ticket !== epoch) return
      const scope = crypto.randomUUID()
      const active: Account = {
        owner, key, scope, queue: Promise.resolve(), editVersion: 0, accentVersion: 0, adoptPending,
        settings: new SettingsSync(
          container!.privateCloudDatabase, stored.settings,
          changes => library.cloud.settings<Awaited<ReturnType<Resolve>>>(scope, changes),
          () => confirm(active), save,
        ),
        playlists: new PlaylistSync(
          container!, owner, stored.playlists, () => confirm(active), save, stored.additions,
        ),
      }
      account = active
      await confirm(active)
      current(active)
      await library.cloud.activate(scope, key)
      current(active)
      browserOwner = key
      await enqueue(active, () => showAccount(active, 0, 0))
      current(active)
      saveLocal(restoreKey!, 'yes')
      publish({ phase: 'signedIn', scope, accountKey: key, problem: undefined })
      finishAuth()
      void enqueue(active, () => refresh(active)).catch(() => syncFailed(active))
    })().catch(() => authFailed(ticket))
    adoption = { owner: user.userRecordName, task }
    void task.then(() => { if (adoption?.task === task) adoption = undefined })
    return task
  }

  function finishAuth(error?: Error) {
    const attempt = authAttempt
    authAttempt = undefined
    attempt?.finish(error)
    controls?.close()
  }

  function endSession(problem: string) {
    initialization = undefined
    leaveAccount()
    publish({ problem })
    finishAuth(new Error(problem))
  }

  function authFailed(ticket: number) {
    if (ticket !== epoch) return
    const problem = 'iCloud sign-in couldn’t finish. Try again.'
    if (!account || adoption) {
      endSession(problem)
      return
    }
    initialization = undefined
    if (state.phase === 'paused') publish({ problem })
    finishAuth(new Error(problem))
  }

  function sessionExpired() {
    initialization = undefined
    publish({ phase: account ? 'paused' : 'signedOut', problem: sessionEnded })
    finishAuth(new Error(sessionEnded))
  }

  function syncFailed(active: Account) {
    if (active === account && state.phase === 'signedIn') publish({ problem: 'Some iCloud content is waiting to sync.' })
  }

  function watchSignIn(sdk: Container) {
    const ticket = epoch
    void sdk.whenUserSignsIn().then(user => {
      void useIdentity(user)
      watchSignIn(sdk)
    }, () => {
      authFailed(ticket)
      watchSignIn(sdk)
    })
  }

  function watchSignOut(sdk: Container) {
    const ticket = epoch
    void sdk.whenUserSignsOut().then(() => {
      leaveAccount()
      watchSignOut(sdk)
      const ticket = epoch
      void sdk.setUpAuth().then(() => {
        if (ticket === epoch) controls?.ready()
      }).catch(() => authFailed(ticket))
    }, () => authFailed(ticket))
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
        void initialize()
      })
    }
    const ticket = epoch
    const task = (async () => {
      if (!container) {
        container = await loadCloudKit(config, controls!)
        watchSignIn(container)
        watchSignOut(container)
      }
      if (ticket !== epoch) return
      const user = await container.setUpAuth()
      if (ticket !== epoch) return
      if (user) await useIdentity(user)
      else if (!adoption) {
        controls!.ready()
        if (account) return
        const problem = canRestore() ? sessionEnded : undefined
        if (restoreKey) saveLocal(restoreKey)
        saveLocal(restoredAccentKey)
        publish({ phase: 'signedOut', accent: browserAccent, problem })
      }
    })().catch(() => {
      if (initialization === task) initialization = undefined
      authFailed(ticket)
    })
    initialization = task
    return task
  }

  function followStoredOwner() {
    const owner = readLocal(ownerKey!)
    if (owner === browserOwner) return
    browserOwner = owner
    if (owner) {
      if (account && account.key !== owner) location.reload()
    } else {
      initialization = undefined
      finishAuth(new Error(signedOut))
      leaveAccount()
    }
  }

  async function syncEdit(active: Account, edit: Promise<void>, editVersion: number, accentVersion: number) {
    await edit
    await enqueue(active, async () => {
      try {
        await confirm(active)
        await active.settings.fetch()
        await active.settings.flush()
        current(active)
        publish({ phase: 'signedIn', problem: undefined })
      } finally {
        await showAccount(active, editVersion, accentVersion)
      }
    })
  }

  function resume() {
    const active = account
    if (!active) {
      if (canRestore()) void initialize()
      return
    }
    active.refreshing ??= enqueue(active, () => refresh(active)).catch(error => {
      if (active === account && code(error) === 'AUTHENTICATION_REQUIRED') sessionExpired()
      else syncFailed(active)
    }).finally(() => { active.refreshing = undefined })
  }

  function renewSession() {
    const active = account
    if (!active || active.renewing || state.phase !== 'signedIn') return
    active.renewing = true
    const finish = () => { active.renewing = false }
    const deadline = window.setTimeout(finish, sessionRenewalDeadline)
    void confirm(active).catch(() => {}).finally(() => {
      window.clearTimeout(deadline)
      finish()
    })
  }

  if (config) {
    library.cloud.subscribeEdits((scope, delta: LibraryPreferences, editVersion: number) => {
      const active = account
      if (!active || active.scope !== scope) return
      active.editVersion = editVersion
      const accentVersion = active.accentVersion
      void syncEdit(active, active.settings.addLibraryEdit(delta), editVersion, accentVersion)
        .catch(() => syncFailed(active))
    })
    window.addEventListener('focus', resume)
    window.addEventListener('online', resume)
    window.addEventListener('storage', event => { if (event.key === ownerKey || event.key === null) followStoredOwner() })
    document.addEventListener('visibilitychange', () => { if (!document.hidden) resume() })
    window.setInterval(renewSession, sessionRenewalMilliseconds)
    void initialize()
  }

  return {
    get state() { return state },
    subscribe(listener) {
      subscribers.add(listener)
      listener(state)
      return () => { subscribers.delete(listener) }
    },
    listeningClearedAt() {
      if (account && state.phase === 'signedIn') return clearBefore(account)
      return browserOwner ? cache.listeningCutoff(browserOwner) : Promise.resolve(undefined)
    },
    listeningStats: period => fromListening(history => library.recordedStats(history, period)),
    listeningInsights: period => fromListening(history => library.recordedInsights(history, period)),
    signIn() {
      if (!config) return Promise.reject(new Error('iCloud is unavailable here.'))
      if (account && state.phase === 'signedIn') return Promise.resolve()
      if (authAttempt) return authAttempt.promise
      let finish!: (error?: Error) => void
      const promise = new Promise<void>((resolve, reject) => { finish = error => error ? reject(error) : resolve() })
      authAttempt = { promise, finish }
      const button = controls?.button
      void initialize()
      controls!.show()
      button?.click()
      return promise
    },
    async signOut() {
      const owner = browserOwner
      finishAuth(new Error(signedOut))
      if (restoreKey) saveLocal(restoreKey)
      await library.cloud.activate(undefined, null).catch(() => {})
      browserOwner = undefined
      if (owner) void cache.forget(owner).catch(() => {})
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
      await syncEdit(active, active.settings.addEdit(edit), editVersion, accentVersion)
        .catch(() => { syncFailed(active); throw new Error('Your accent is saved here and waiting for iCloud.') })
    },
    editActions: edit => editSetting(settings => settings.editActions(edit)),
    editPins: command => editSetting(settings => settings.editPins(command)),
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
    async createSharedPlaylist(title) {
      const active = requireAccount()
      return enqueue(active, async () => {
        const id = await active.playlists.create(title)
        await showAccount(active, active.editVersion, active.accentVersion)
        return id
      })
    },
    async editSharedPlaylist(id, command) {
      const active = requireAccount()
      return enqueue(active, async () => {
        try {
          await active.playlists.edit(id, command)
        } finally {
          await showAccount(active, active.editVersion, active.accentVersion)
        }
      })
    },
    async addToSharedPlaylist(id, tracks) {
      const active = requireAccount()
      return enqueue(active, async () => {
        try {
          await active.playlists.add(id, tracks, () => library.cloud.songs(tracks))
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
