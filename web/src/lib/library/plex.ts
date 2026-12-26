import type { StreamingQuality } from '../contract'
import { streamingBitrate } from './streamingQuality'

export interface PlexItem {
  key: string
  ratingKey?: string
  distance?: number
  historyKey?: string
  viewedAt?: number
  accountID?: number
  title?: string
  type?: string
  parentTitle?: string
  grandparentTitle?: string
  originalTitle?: string
  parentRatingKey?: string
  grandparentRatingKey?: string
  librarySectionID?: number
  librarySectionTitle?: string
  year?: number
  leafCount?: number
  userRating?: number
  duration?: number
  index?: number
  parentIndex?: number
  viewCount?: number
  addedAt?: number
  lastViewedAt?: number
  lastRatedAt?: number
  updatedAt?: number
  thumb?: string
  parentThumb?: string
  grandparentThumb?: string
  art?: string
  summary?: string
  studio?: string
  originallyAvailableAt?: string
  composite?: string
  smart?: boolean
  owned?: boolean
  readOnly?: boolean
  canEdit?: boolean
  playlistType?: string
  playlistItemID?: string | number
  Genre?: { tag: string }[]
  Style?: { tag: string }[]
  Similar?: { tag: string }[]
  Country?: { tag: string }[]
  Format?: { tag: string }[]
  Media?: {
    container?: string
    audioCodec?: string
    audioChannels?: number
    bitrate?: number | string
    Part?: { key?: string; file?: string; size?: number; Stream?: PlexStream[] }[]
  }[]
}

interface PlexStream {
  id?: string | number
  key?: string
  streamType: number
  codec?: string
  bitrate?: number | string
  samplingRate?: number
  bitDepth?: number
  channels?: number
  format?: string
  provider?: string
}

interface PlexHub {
  hubIdentifier?: string
  key?: string
  hubKey?: string
  title: string
  context?: string
  type?: string
  size?: number
  more?: boolean
  Metadata?: PlexItem[]
}

export interface MediaContainer {
  size: number
  librarySectionID?: number | string
  totalSize?: number
  offset?: number
  Metadata?: PlexItem[]
  Directory?: PlexItem[]
  Hub?: PlexHub[]
}

export interface Connection {
  uri: string
  local: boolean
  relay?: boolean
}

export interface Resource {
  name: string
  clientIdentifier: string
  provides: string
  accessToken?: string
  owned?: boolean
  connections: Connection[]
}

export interface Account {
  id: string
  name: string
}

interface Pin {
  id: number
  code: string
  expiresAt?: string
  authToken?: string
}

const product = 'Ensemble'
export const identifier = 'com.plexapp.plugins.library'
const plexTV = 'https://plex.tv'
const pageSize = 500
const serverUnavailable = 'This Plex server can’t be reached.'

export class LibraryError extends Error {}

export class PlexError extends LibraryError {
  readonly status: number

  constructor(status: number) {
    super(status === 401 || status === 403 ? 'Plex denied access.' : 'Plex couldn’t complete the request.')
    this.status = status
  }
}

export function safeLabel(value: string | undefined, fallback: string) {
  const label = value?.trim()
  return label && !/[@:/]|(?:\d{1,3}\.){3}\d{1,3}|\b[\w-]+(?:\.[\w-]+)*\.[a-z]{2,}\b/i.test(label)
    ? label : fallback
}

export function serverPath(path: string | undefined): path is string {
  return !!path && /^\/(?!\/)[^\\\u0000-\u0020]*$/.test(path)
}

function secureOrigin(uri: string): string | undefined {
  try {
    const url = new URL(uri)
    if (url.protocol === 'https:' && url.hostname.endsWith('.plex.direct') && !url.username && !url.password) {
      return url.origin
    }
  } catch {
    return undefined
  }
}

export async function selectAddress(
  connections: Connection[],
  probe: (origin: string, signal: AbortSignal) => Promise<{ playable: boolean }>,
  graceMs = 350,
  playableWaitMs = 5000,
): Promise<string> {
  const ranked = new Map<string, number>()
  for (const connection of connections) {
    const origin = secureOrigin(connection.uri)
    if (!origin) continue
    const rank = connection.relay ? 2 : connection.local ? 0 : 1
    ranked.set(origin, Math.min(rank, ranked.get(origin) ?? rank))
  }
  if (!ranked.size) throw new LibraryError(serverUnavailable)

  const controller = new AbortController()
  try {
    return await new Promise<string>((resolve, reject) => {
      let remaining = ranked.size
      let best: { origin: string; rank: number; playable: boolean } | undefined
      let timer: ReturnType<typeof setTimeout> | undefined
      const pending = [...ranked.values()]
      const finish = () => {
        clearTimeout(timer)
        if (best) resolve(best.origin)
        else reject(new LibraryError(serverUnavailable))
      }
      for (const [origin, rank] of ranked) {
        void Promise.resolve().then(() => probe(origin, controller.signal)).then(({ playable }) => {
          if (playable && !best?.playable) {
            clearTimeout(timer)
            timer = setTimeout(finish, graceMs)
          } else timer ??= setTimeout(finish, playableWaitMs)
          if (!best || (playable === best.playable ? rank < best.rank : playable)) best = { origin, rank, playable }
        }, () => {}).finally(() => {
          pending.splice(pending.indexOf(rank), 1)
          if (--remaining === 0 || (best?.playable && pending.every(rank => rank >= best!.rank))) finish()
        })
      }
    })
  } finally {
    controller.abort()
  }
}

export class PlexAccount {
  readonly clientID: string
  readonly pageCanLoad: (origin: string) => Promise<boolean>

  constructor(clientID: string, pageCanLoad: (origin: string) => Promise<boolean>) {
    this.clientID = clientID
    this.pageCanLoad = pageCanLoad
  }

  private headers(token?: string) {
    return {
      Accept: 'application/json',
      'X-Plex-Client-Identifier': this.clientID,
      'X-Plex-Product': product,
      'X-Plex-Version': '1.0',
      'X-Plex-Platform': 'Web',
      'X-Plex-Device': 'Browser',
      'X-Plex-Device-Name': product,
      ...(token ? { 'X-Plex-Token': token } : {}),
    }
  }

  async send(url: URL, token?: string, options: RequestInit = {}, timeout = true) {
    const { headers, signal, ...init } = options
    const deadline = timeout ? AbortSignal.timeout(15_000) : undefined
    let response: Response
    try {
      response = await fetch(url, {
        ...init, headers: { ...this.headers(token), ...headers },
        redirect: 'error', referrerPolicy: 'no-referrer', credentials: 'omit', cache: 'no-store',
        signal: deadline && signal ? AbortSignal.any([signal, deadline]) : signal ?? deadline,
      })
    } catch {
      throw new PlexError(0)
    }
    if (!response.ok) throw new PlexError(response.status)
    return response
  }

  private async accountRequest<T>(path: string, token?: string, options?: RequestInit): Promise<T> {
    return (await this.send(new URL(path, plexTV), token, options)).json()
  }

  async openPin(signal?: AbortSignal) {
    const pin = await this.accountRequest<Pin>('/api/v2/pins', undefined, {
      method: 'POST', body: new URLSearchParams({ strong: 'true' }), signal,
      headers: { 'X-Plex-Provides': 'controller' },
    })
    if (!Number.isSafeInteger(pin.id) || !pin.code) throw new Error('Plex couldn’t start sign-in.')
    const query = new URLSearchParams({ clientID: this.clientID, code: pin.code, 'context[device][product]': product })
    return { pin, link: 'https://app.plex.tv/auth#?' + query }
  }

  async finishPin(pin: Pin, signal: AbortSignal) {
    const expires = Math.min(Date.parse(pin.expiresAt ?? '') || Infinity, Date.now() + 300_000)
    while (!signal.aborted && Date.now() < expires) {
      const reply = await this.accountRequest<Pin>(`/api/v2/pins/${pin.id}`, undefined, { signal })
      if (reply.authToken) return reply.authToken
      await new Promise(resolve => setTimeout(resolve, 1500))
    }
    throw new Error(signal.aborted ? 'Plex sign-in was canceled.' : 'Plex sign-in expired. Start again.')
  }

  async identify(token: string, signal?: AbortSignal): Promise<Account> {
    const user = await this.accountRequest<{ uuid: string; username?: string; title?: string }>('/api/v2/user', token, { signal })
    if (!validScope(user.uuid)) throw new Error('Plex couldn’t identify this account.')
    return { id: user.uuid, name: safeLabel(user.title, safeLabel(user.username, 'Plex Account')) }
  }

  async servers(token: string, signal: AbortSignal) {
    const resources = await this.accountRequest<Resource[]>(
      '/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1', token, { signal },
    )
    if (!Array.isArray(resources) || resources.some(resource => typeof resource?.provides !== 'string')) {
      throw new Error('Plex couldn’t list servers.')
    }
    const servers = resources.filter(resource => resource.provides.split(',').includes('server'))
    if (servers.some(server => !validScope(server.clientIdentifier) || typeof server.name !== 'string'
      || !Array.isArray(server.connections) || (server.accessToken != null && typeof server.accessToken !== 'string'))) {
      throw new Error('Plex returned incomplete server details.')
    }
    return servers.map(server => new PlexServer(this, server, server.accessToken || token, signal))
  }
}

export const validScope = (value: unknown): value is string => typeof value === 'string' && /^[\w-]+$/.test(value)
export const itemID = (item: PlexItem) => typeof item.ratingKey === 'string' && item.ratingKey.trim() === item.ratingKey
  ? item.ratingKey : undefined

export class PlexServer {
  origin?: string
  onAddress?: (origin?: string) => void
  onUnreachable?: () => void
  private pending?: Promise<string>

  private readonly client: PlexAccount
  readonly resource: Resource
  private readonly token: string
  private readonly signal: AbortSignal

  constructor(client: PlexAccount, resource: Resource, token: string, signal: AbortSignal) {
    this.client = client
    this.resource = resource
    this.token = token
    this.signal = signal
  }

  get id() { return this.resource.clientIdentifier }
  get name() { return safeLabel(this.resource.name, 'Plex Server') }

  disconnect() {
    this.origin = undefined
    this.pending = undefined
    this.onAddress?.()
  }

  connect(exclude?: string) {
    if (this.origin) return Promise.resolve(this.origin)
    if (this.pending) return this.pending
    const connections = this.resource.connections.filter(connection => secureOrigin(connection?.uri) !== exclude)
    const pending = selectAddress(connections, async (origin, signal) => {
      const [response, playable] = await Promise.all([
        this.client.send(new URL('/library/sections', origin), this.token, { signal: AbortSignal.any([this.signal, signal]) }),
        this.client.pageCanLoad(origin),
      ])
      whole(unpack(await response.json()))
      return { playable }
    }).then(origin => {
      if (this.pending === pending) {
        this.origin = origin
        this.onAddress?.(origin)
      }
      return origin
    }).catch(error => {
      if (this.pending === pending && !exclude) this.onUnreachable?.()
      throw error
    }).finally(() => {
      if (this.pending === pending) this.pending = undefined
    })
    this.pending = pending
    return pending
  }

  async request(path: string, query: Record<string, string> = {}, options: { method?: string; retry?: boolean; keepAddress?: boolean; signal?: AbortSignal } = {}) {
    if (!serverPath(path)) throw new Error('Plex returned an invalid media path.')
    const send = (origin: string) => {
      const url = new URL(path, origin)
      for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
      const signal = options.signal ? AbortSignal.any([options.signal, this.signal]) : this.signal
      return this.client.send(url, this.token, { signal, method: options.method })
    }
    const origin = await this.connect()
    try {
      return await send(origin)
    } catch (error) {
      if (this.signal.aborted || options.signal?.aborted || !(error instanceof PlexError)
        || (error.status > 0 && error.status < 500 && error.status !== 401 && error.status !== 403)) throw error
      if (this.origin === origin && !options.keepAddress) this.disconnect()
      if (options.retry === false) throw error
      const replacement = await this.connect(origin).catch(() => {
        if (this.signal.aborted) throw error
        return this.connect()
      })
      return send(replacement)
    }
  }

  async container(path: string, query?: Record<string, string>, options?: { method?: string; retry?: boolean; keepAddress?: boolean; signal?: AbortSignal }) {
    return unpack(await (await this.request(path, query, options)).json())
  }

  url(origin: string, path: string, query: Record<string, string> = {}) {
    if (!serverPath(path) || !this.resource.connections.some(connection => secureOrigin(connection?.uri) === origin)) {
      throw new Error('Plex returned an invalid media path.')
    }
    const url = new URL(path, origin)
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
    url.searchParams.set('X-Plex-Token', this.token)
    url.searchParams.set('X-Plex-Client-Identifier', this.client.clientID)
    return url.toString()
  }

  notifications(signal: AbortSignal) {
    if (!this.origin) throw new PlexError(0)
    return this.client.send(new URL('/:/eventsource/notifications', this.origin), this.token, {
      headers: { Accept: 'text/event-stream' }, signal: AbortSignal.any([signal, this.signal]),
    }, false)
  }

  async stream(item: PlexItem, quality: StreamingQuality = 'high') {
    const origin = await this.connect()
    const media = item.Media?.[0]
    const part = media?.Part?.[0]
    const limit = streamingBitrate[quality]
    const bitrate = positiveBitrate(part?.Stream?.find(stream => stream.streamType === 2)?.bitrate) ?? positiveBitrate(media?.bitrate)
    const canDirectPlay = limit === undefined || (bitrate !== undefined && bitrate <= limit)
    const direct = canDirectPlay && serverPath(part?.key) && part.key.startsWith('/library/parts/')
      ? { url: this.url(origin, part.key), contentType: contentType(media?.container) } : undefined
    const session = crypto.randomUUID()
    const nativeURL = this.url(origin, '/music/:/transcode/universal/start.m3u8', {
      path: '/library/metadata/' + encodeURIComponent(item.ratingKey!), protocol: 'hls',
      mediaIndex: '0', partIndex: '0', offset: '0', directPlay: '0', directStream: '0', directStreamAudio: '0',
      hasMDE: '1', session, transcodeSessionId: session,
      ...(limit === undefined ? {} : { musicBitrate: String(limit), audioBitrate: String(limit) }),
      'X-Plex-Session-Identifier': session, 'X-Plex-Product': product, 'X-Plex-Platform': 'Web',
      'X-Plex-Device': 'Browser', 'X-Plex-Device-Name': product,
      'X-Plex-Client-Profile-Extra': 'add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)',
    })
    const url = new URL(nativeURL)
    url.searchParams.delete('X-Plex-Token')
    return { direct, hls: { url: url.toString(), headers: { 'X-Plex-Token': this.token }, nativeURL } }
  }
}

export function positiveBitrate(value: number | string | undefined) {
  const bitrate = typeof value === 'string' ? Number(value) : value
  return bitrate && Number.isFinite(bitrate) && bitrate > 0 ? bitrate : undefined
}

function contentType(container: string | undefined) {
  const types: Record<string, string> = { mp3: 'audio/mpeg', flac: 'audio/flac', mp4: 'audio/mp4', m4a: 'audio/mp4',
    wav: 'audio/wav', aac: 'audio/aac', ogg: 'audio/ogg', opus: 'audio/ogg' }
  return container ? types[container] : undefined
}

function unpack(value: { MediaContainer?: MediaContainer }) {
  const container = value?.MediaContainer
  if (!container || !Number.isSafeInteger(container.size) || container.size < 0
    || (container.Directory !== undefined && !Array.isArray(container.Directory))
    || (container.Metadata !== undefined && !Array.isArray(container.Metadata))
    || (container.Directory !== undefined && container.Metadata !== undefined)) {
    throw new Error('Plex returned incomplete library data.')
  }
  return container
}

export function whole(page: MediaContainer) {
  const items = page.Directory ?? page.Metadata ?? []
  if (items.length !== page.size || (page.totalSize !== undefined && page.totalSize !== items.length)
    || (page.offset !== undefined && page.offset !== 0)) throw new Error('Plex returned incomplete library data.')
  return items
}

export async function completePages(
  read: (query: Record<string, string>) => Promise<MediaContainer>,
  identity: (item: PlexItem) => string | undefined,
): Promise<PlexItem[]> {
  const items: PlexItem[] = []
  const seen = new Set<string>()
  let total: number | undefined
  do {
    const page = await read({
      'X-Plex-Container-Start': String(items.length), 'X-Plex-Container-Size': String(pageSize),
    })
    const batch = page.Metadata ?? page.Directory ?? []
    if (!Array.isArray(batch) || page.size !== batch.length || !Number.isSafeInteger(page.totalSize)
      || (total !== undefined && page.totalSize !== total)
      || (page.offset ?? 0) !== items.length || items.length + batch.length > page.totalSize!
      || (!batch.length && items.length !== page.totalSize)) throw new Error('Plex returned incomplete library data.')
    total = page.totalSize!
    for (const item of batch) {
      const id = item && identity(item)
      if (!id || seen.has(id)) throw new Error('Plex returned inconsistent library data.')
      seen.add(id)
      items.push(item)
    }
  } while (items.length < total)
  return items
}
