import { WASI } from '@bjorn3/browser_wasi_shim'

interface Exports extends WebAssembly.Exports {
  memory: WebAssembly.Memory
  _initialize: () => void
  ensemble_alloc: (size: number) => number
  ensemble_free: (pointer: number) => void
  ensemble_run: (input: number, size: number, length: number) => number
}

export async function instantiateRules(bytes: ArrayBuffer, locale: string) {
  const wasi = new WASI([], [], [])
  const { instance } = await WebAssembly.instantiate(bytes, { wasi_snapshot_preview1: wasi.wasiImport })
  const exports = instance.exports as Exports
  wasi.initialize({ exports })
  const encoder = new TextEncoder()
  const decoder = new TextDecoder()
  return <T>(request: object): T => {
    const bytes = encoder.encode(JSON.stringify({ ...request, locale }))
    const input = exports.ensemble_alloc(bytes.length)
    const info = exports.ensemble_alloc(4)
    let output = 0
    try {
      if (!input || !info) throw new Error('The library rules ran out of memory.')
      new Uint8Array(exports.memory.buffer, input, bytes.length).set(bytes)
      output = exports.ensemble_run(input, bytes.length, info)
      if (!output) throw new Error('The library rules couldn’t read this data.')
      const length = new DataView(exports.memory.buffer, info, 4).getUint32(0, true)
      return JSON.parse(decoder.decode(new Uint8Array(exports.memory.buffer, output, length)))
    } finally {
      if (output) exports.ensemble_free(output)
      if (info) exports.ensemble_free(info)
      if (input) exports.ensemble_free(input)
    }
  }
}

export type Rules = Awaited<ReturnType<typeof instantiateRules>>

export async function loadRules(locale: string) {
  const response = await fetch(import.meta.env.BASE_URL + 'rules.wasm')
  if (!response.ok) throw new Error('The library rules couldn’t load.')
  return instantiateRules(await response.arrayBuffer(), locale)
}
