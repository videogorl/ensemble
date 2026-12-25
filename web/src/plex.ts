import type { Album, Track, Library } from './rules'

interface Connection {
  uri: string
  local: boolean
  relay?: boolean
}

interface Server {
  name: string
  clientIdentifier: string
  provides: string
  accessToken?: string
  connections: Connection[]
}

interface Section {
  key: string
  type: string
}

interface Item {
  ratingKey: string
  key: string
  title: string
  parentTitle?: string
  grandparentTitle?: string
  originalTitle?: string
  parentRatingKey?: string
  year?: number
  leafCount?: number
  userRating?: number
  duration?: number
  index?: number
  parentIndex?: number
  viewCount?: number
  Genre?: { tag: string }[]
  Media?: { Part?: { key: string }[] }[]
}

interface Container {
  MediaContainer: {
    Directory?: Section[]
    Metadata?: Item[]
    size: number
    totalSize?: number
    offset?: number
  }
}

interface Pin {
  id: number
  code: string
  expiresAt?: string
  authToken?: string
}

export interface Playable {
  track: Track
  serverID: string
  stream: (mode: 'direct' | 'hls') => URL
}

export interface ServerResult {
  name: string
  routes: { path: string; error: string }[]
  libraries: number
  pages: number
  albums: number
  tracks: number
  error?: string
}

const plex = 'https://plex.tv'
const product = 'Ensemble Web Probe'
const clientID = crypto.randomUUID()

export function errorText(error: unknown) {
  if (typeof error === 'object' && error !== null) {
    const { name, message, reason, serverErrorCode, code } = error as Record<string, unknown>
    const fields = [serverErrorCode ?? code ?? name, reason ?? message]
      .filter(value => typeof value === 'string' || typeof value === 'number')
    if (fields.length) return fields.join(': ')
  }
  return typeof error === 'string' ? error : 'Unknown error'
}

const sensitive = new Set<string>()

export function rememberSensitive(value: string) {
  if (value) sensitive.add(value)
}

export function redact(value: string) {
  for (const secret of sensitive) {
    value = value.replaceAll(secret, '[redacted]').replaceAll(encodeURIComponent(secret), '[redacted]')
  }
  return value
    .replace(/(?:https?|wss?):\/\/[^\s"'<>]+/gi, '[URL]')
    .replace(/[\w.+%-]+@[\w.-]+\.[a-z]{2,}/gi, '[email]')
    .replace(/\b(?:[\w-]+\.)+(?:plex\.direct|local|lan)\b(?::\d+)?/gi, '[server]')
    .replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b(?::\d+)?/g, '[address]')
    .replace(/\b(?:[0-9a-f]{0,4}:){2,}[0-9a-f:]+\b/gi, '[address]')
    .replace(/((?:token|authorization)\s*[:=]\s*)(?:Bearer\s+)?[^\s;&,"']+/gi, '$1[redacted]')
}

async function request<T>(url: URL, label: string, token?: string, body?: URLSearchParams): Promise<T> {
  const headers = new Headers({ Accept: 'application/json', 'X-Plex-Client-Identifier': clientID })
  if (url.origin === plex) {
    headers.set('X-Plex-Product', product)
    headers.set('X-Plex-Version', '1.0')
    headers.set('X-Plex-Platform', 'Web')
    headers.set('X-Plex-Device', 'Browser')
    headers.set('X-Plex-Device-Name', product)
    headers.set('X-Plex-Provides', 'controller')
  }
  if (token) headers.set('X-Plex-Token', token)
  const response = await fetch(url, {
    headers, method: body ? 'POST' : 'GET', body, redirect: 'error', referrerPolicy: 'no-referrer',
    signal: AbortSignal.timeout(30_000),
  })
  if (!response.ok) throw new Error(`${label}: HTTP ${response.status} ${response.statusText}`)
  return response.json()
}

export async function startPin() {
  const pin = await request<Pin>(new URL('/api/v2/pins', plex), 'Create Plex PIN', undefined,
    new URLSearchParams({ strong: 'true' }))
  if (!pin.id || !pin.code) throw new Error('Plex returned a PIN without an ID or code')
  rememberSensitive(pin.code)
  const query = new URLSearchParams({
    clientID,
    code: pin.code,
    'context[device][product]': product,
  })
  return { pin, link: 'https://app.plex.tv/auth#?' + query }
}

export async function pollPin(pin: Pin): Promise<string> {
  const end = Math.min(Date.parse(pin.expiresAt ?? '') || Infinity, Date.now() + 5 * 60_000)
  while (Date.now() < end) {
    const reply = await request<Pin>(new URL(`/api/v2/pins/${pin.id}`, plex), 'Check Plex PIN')
    if (reply.authToken) {
      rememberSensitive(reply.authToken)
      return reply.authToken
    }
    await new Promise(resolve => setTimeout(resolve, 1500))
  }
  throw new Error('Plex PIN expired. Start Plex sign-in again.')
}

function secureOrigin(connection: Connection): string | undefined {
  try {
    const url = new URL(connection.uri)
    if (url.protocol === 'https:' && url.hostname.endsWith('.plex.direct')
      && !url.username && !url.password) return url.origin
  } catch {
    return undefined
  }
}

async function pages(origin: string, token: string, section: Section, type: '9' | '10', stats: ServerResult) {
  const items: Item[] = []
  let total: number | undefined
  const keys = new Set<string>()
  do {
    const url = new URL(`/library/sections/${encodeURIComponent(section.key)}/all`, origin)
    url.search = new URLSearchParams({
      type,
      'X-Plex-Container-Start': String(items.length),
      'X-Plex-Container-Size': '500',
      ...(type === '10' ? { includeMedia: '1', includeElements: 'Media' } : {}),
    }).toString()
    const label = `${type === '9' ? 'Albums' : 'Tracks'} at offset ${items.length}`
    const { MediaContainer: page } = await request<Container>(url, label, token)
    const batch = page.Metadata ?? []
    if (page.size !== batch.length || typeof page.totalSize !== 'number'
      || (total !== undefined && total !== page.totalSize)
      || (page.offset !== undefined && page.offset !== items.length)
      || items.length + batch.length > page.totalSize
      || (batch.length === 0 && items.length !== page.totalSize)) {
      throw new Error(`${label}: inconsistent Plex page`)
    }
    total = page.totalSize
    for (const item of batch) {
      if (!item.ratingKey || typeof item.title !== 'string' || keys.has(item.ratingKey)) {
        throw new Error(`${label}: missing or repeated Plex metadata`)
      }
      keys.add(item.ratingKey)
      items.push(item)
    }
    stats.pages++
  } while (items.length < total)
  return items
}

function playable(track: Track, serverID: string, origin: string, token: string): Playable {
  return {
    track, serverID,
    stream(mode) {
      let url: URL
      if (mode === 'direct') {
        if (!track.streamKey?.startsWith('/library/parts/')) throw new Error('Track has no direct file part')
        url = new URL(track.streamKey, origin)
      } else {
        const session = crypto.randomUUID()
        url = new URL('/music/:/transcode/universal/start.m3u8', origin)
        url.search = new URLSearchParams({
          path: '/library/metadata/' + track.id,
          protocol: 'hls', mediaIndex: '0', partIndex: '0', offset: '0',
          directPlay: '0', directStream: '0', directStreamAudio: '0', hasMDE: '1',
          musicBitrate: '192', audioBitrate: '192',
          session, transcodeSessionId: session, 'X-Plex-Session-Identifier': session,
          'X-Plex-Product': product, 'X-Plex-Platform': 'Web', 'X-Plex-Device': 'Browser',
          'X-Plex-Device-Name': product,
          'X-Plex-Client-Profile-Extra': 'add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)',
        }).toString()
      }
      url.searchParams.set('X-Plex-Token', token)
      url.searchParams.set('X-Plex-Client-Identifier', clientID)
      return url
    },
  }
}

export async function fetchLibrary(accountToken: string, remoteOnly: boolean) {
  const start = performance.now()
  const [user, resources] = await Promise.all([
    request<{ uuid: string }>(new URL('/api/v2/user', plex), 'Read Plex account identity', accountToken),
    request<Server[]>(new URL('/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1', plex),
      'List Plex resources', accountToken),
  ])
  if (!user.uuid) throw new Error('Plex account response has no UUID')
  const servers = resources.filter(resource => resource.provides.split(',').includes('server'))
    .sort((a, b) => a.name.localeCompare(b.name, navigator.language, { sensitivity: 'accent' }))
  const library: Library = { albums: [], tracks: [] }
  let song: Playable | undefined
  let mp3: Playable | undefined
  const results: ServerResult[] = []

  for (const server of servers) {
    rememberSensitive(server.accessToken ?? '')
    const token = server.accessToken ?? accountToken
    const stats: ServerResult = { name: server.name, routes: [], libraries: 0, pages: 0, albums: 0, tracks: 0 }
    results.push(stats)
    const routes = server.connections
      .filter(route => !remoteOnly || !route.local)
      .sort((a, b) => +(a.relay ?? false) - +(b.relay ?? false) || +b.local - +a.local)
    let complete = false
    for (const route of routes) {
      const origin = secureOrigin(route)
      if (!origin) continue
      rememberSensitive(origin)
      rememberSensitive(new URL(origin).host)
      const path = route.local ? 'Local HTTPS' : route.relay ? 'Relay HTTPS' : 'Remote HTTPS'
      stats.pages = 0
      try {
        const { MediaContainer: page } = await request<Container>(new URL('/library/sections', origin), 'Library sections', token)
        const sections = page.Directory ?? []
        if (sections.length !== page.size) throw new Error('Incomplete library section response')
        const music = sections.filter(section => section.type === 'artist')
        const albums: Album[] = []
        const tracks: Track[] = []
        for (const section of music) {
          const sourceCompositeKey = `plex:${user.uuid}:${server.clientIdentifier}:${section.key}`
          for (const item of await pages(origin, token, section, '9', stats)) {
            albums.push({
              id: item.ratingKey, key: item.key, title: item.title, artistName: item.parentTitle,
              albumArtist: item.parentTitle, year: item.year, trackCount: item.leafCount ?? 0,
              rating: Math.trunc(item.userRating ?? 0), genres: item.Genre?.map(genre => genre.tag) ?? [],
              sourceCompositeKey,
            })
          }
          for (const item of await pages(origin, token, section, '10', stats)) {
            tracks.push({
              id: item.ratingKey, key: item.key, title: item.title, artistName: item.originalTitle ?? item.grandparentTitle,
              albumArtistName: item.grandparentTitle, albumName: item.parentTitle, albumRatingKey: item.parentRatingKey,
              trackNumber: item.index ?? 0, discNumber: item.parentIndex ?? 1, duration: (item.duration ?? 0) / 1000,
              streamKey: item.Media?.[0]?.Part?.[0]?.key, rating: Math.trunc(item.userRating ?? 0),
              playCount: item.viewCount ?? 0, genres: [], sourceCompositeKey,
            })
          }
        }
        library.albums.push(...albums)
        library.tracks.push(...tracks)
        const first = song ? undefined : tracks.find(track => track.streamKey)
        if (first) song = playable(first, server.clientIdentifier, origin, token)
        const mp3Track = mp3 ? undefined : tracks.find(track => /\.mp3$/i.test(track.streamKey ?? ''))
        if (mp3Track) mp3 = playable(mp3Track, server.clientIdentifier, origin, token)
        Object.assign(stats, { libraries: music.length, albums: albums.length, tracks: tracks.length })
        stats.routes.push({ path, error: '' })
        complete = true
        break
      } catch (error) {
        stats.routes.push({ path, error: redact(errorText(error)) })
      }
    }
    if (!complete) stats.error = stats.routes.length ? 'All HTTPS routes failed' : 'No eligible *.plex.direct HTTPS route'
  }
  return { library, results, song: mp3 ?? song, ms: performance.now() - start }
}
