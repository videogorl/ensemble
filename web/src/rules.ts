import { WASI } from '@bjorn3/browser_wasi_shim'

export interface Album {
  id: string
  key: string
  title: string
  artistName?: string
  albumArtist?: string
  year?: number
  trackCount: number
  rating: number
  genres: string[]
  sourceCompositeKey: string
}

export interface Track {
  id: string
  key: string
  title: string
  artistName?: string
  albumArtistName?: string
  albumName?: string
  albumRatingKey?: string
  trackNumber: number
  discNumber: number
  duration: number
  streamKey?: string
  rating: number
  playCount: number
  genres: string[]
  sourceCompositeKey: string
}

export interface Library {
  albums: Album[]
  tracks: Track[]
}

export interface AlbumRow {
  id: string
  title: string
  artist?: string
  copies: string[]
}

interface Result {
  error?: string
  albums?: AlbumRow[]
  trackIDs?: string[]
  mutationCount?: number
}

interface Exports extends WebAssembly.Exports {
  memory: WebAssembly.Memory
  _initialize: () => void
  probe_alloc: (size: number) => number
  probe_free: (pointer: number) => void
  probe_run: (input: number, size: number, length: number) => number
}

let loading: Promise<{ exports: Exports; loadMs: number; wasmBytes: number }> | undefined

function load() {
  return loading ??= (async () => {
    const start = performance.now()
    const response = await fetch(import.meta.env.BASE_URL + 'rules.wasm')
    if (!response.ok) throw new Error(`rules.wasm: HTTP ${response.status} ${response.statusText}`)
    const bytes = await response.arrayBuffer()
    const wasi = new WASI([], [], [])
    const { instance } = await WebAssembly.instantiate(bytes, { wasi_snapshot_preview1: wasi.wasiImport })
    const exports = instance.exports as Exports
    wasi.initialize({ exports })
    return { exports, loadMs: performance.now() - start, wasmBytes: bytes.byteLength }
  })().catch(error => {
    loading = undefined
    throw error
  })
}

export async function runRules(input: Library | { hiddenMutations: string }) {
  const { exports, loadMs, wasmBytes } = await load()
  const transferStart = performance.now()
  const bytes = new TextEncoder().encode(JSON.stringify({ locale: navigator.language, ...input }))
  const inputPointer = exports.probe_alloc(bytes.length)
  const infoPointer = exports.probe_alloc(16)
  let outputPointer = 0
  try {
    if (!inputPointer || !infoPointer) throw new Error('Wasm input allocation failed')
    new Uint8Array(exports.memory.buffer, inputPointer, bytes.length).set(bytes)
    const callStart = performance.now()
    outputPointer = exports.probe_run(inputPointer, bytes.length, infoPointer)
    const callMs = performance.now() - callStart
    if (!outputPointer) throw new Error('Wasm output allocation failed')
    const info = new DataView(exports.memory.buffer, infoPointer, 16)
    const length = info.getUint32(0, true)
    const text = new TextDecoder().decode(new Uint8Array(exports.memory.buffer, outputPointer, length))
    const result: Result = JSON.parse(text)
    if (result.error) throw new Error(result.error)
    return {
      result,
      loadMs,
      wasmBytes,
      inputBytes: bytes.length,
      outputBytes: length,
      transferMs: performance.now() - transferStart - callMs,
      callMs,
      mergeMs: info.getFloat64(8, true),
    }
  } finally {
    if (outputPointer) exports.probe_free(outputPointer)
    if (infoPointer) exports.probe_free(infoPointer)
    if (inputPointer) exports.probe_free(inputPointer)
  }
}

const collator = new Intl.Collator(navigator.language, { numeric: true })
const artistCollator = new Intl.Collator(navigator.language, { sensitivity: 'accent' })

export function compareTitles(left: string, right: string) {
  return collator.compare(left.replace(/^(the|a|an) /i, ''), right.replace(/^(the|a|an) /i, ''))
}

export function orderLibrary(library: Library): Library {
  const byID = (a: { id: string }, b: { id: string }) => +(a.id > b.id) - +(a.id < b.id)
  const albums = library.albums.slice()
    .sort((a, b) => artistCollator.compare(a.artistName ?? '', b.artistName ?? '') || (b.year ?? 0) - (a.year ?? 0))
    .sort((a, b) => compareTitles(a.title, b.title) || byID(a, b))
  return { albums, tracks: library.tracks.slice().sort((a, b) => compareTitles(a.title, b.title) || byID(a, b)) }
}
