import { PlexError, type PlexItem, type PlexServer } from './plex'

const audioStream = (item?: PlexItem) => item?.Media?.[0]?.Part?.[0]?.Stream?.find(stream => stream.streamType === 2)

export async function loadWaveform(server: PlexServer, item: PlexItem): Promise<number[]> {
  try {
    const stream = audioStream(item)?.id ?? audioStream((await server.container(
      '/library/metadata/' + encodeURIComponent(item.ratingKey!), { includeMedia: '1' },
    )).Metadata?.[0])?.id
    if (stream == null || !/^\d+$/.test(String(stream))) return []
    const response = await server.request('/library/streams/' + stream + '/levels', { subsample: '128' })
    const { loudness } = await response.json() as { loudness?: unknown }
    const raw = Array.isArray(loudness) ? loudness : typeof loudness === 'string' ? loudness.split(',').map(Number) : []
    const samples = raw.slice(0, 200).filter((value): value is number => typeof value === 'number' && Number.isFinite(value))
    if (!samples.length) return []
    const min = Math.min(...samples)
    const range = Math.max(...samples) - min
    return samples.map(value => range ? 0.1 + 0.9 * ((value - min) / range) ** 1.5 : 0.6)
  } catch (error) {
    if (error instanceof PlexError && error.status === 404) return []
    throw error
  }
}
