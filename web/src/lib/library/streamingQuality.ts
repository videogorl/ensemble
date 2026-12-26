import type { StreamingQuality } from '../contract'

export const streamingBitrate: Record<StreamingQuality, number | undefined> = {
  original: undefined,
  high: 320,
  medium: 192,
  low: 128,
}

export const isStreamingQuality = (value: unknown): value is StreamingQuality =>
  typeof value === 'string' && Object.hasOwn(streamingBitrate, value)
