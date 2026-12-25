import type { LyricLine } from '../contract'
import { PlexError, serverPath } from './plex'
import type { PlexServer } from './plex'

export async function loadLyrics(server: PlexServer, id: string): Promise<LyricLine[]> {
  const { Metadata } = await server.container('/library/metadata/' + encodeURIComponent(id), { includeMedia: '1' })
  const streams = Metadata?.[0]?.Media?.flatMap(media => media.Part?.flatMap(part => part.Stream ?? []) ?? []) ?? []
  const lyrics = streams.filter(stream => stream.streamType === 4 && serverPath(stream.key)
    && !/chord/i.test(stream.format ?? ''))
    .sort((a, b) => Number(b.format === 'lrc') - Number(a.format === 'lrc'))
  for (const stream of lyrics) {
    try {
      const response = await server.request(stream.key!, stream.format === 'lrc' && /local/i.test(stream.provider ?? '')
        ? { format: 'lrc' } : { format: 'xml', includeInlineAttribution: '1' })
      const lines = parseLyrics(await response.text())
      if (lines.length) return lines
    } catch (error) {
      if (!(error instanceof PlexError) || error.status !== 404) throw error
    }
  }
  return []
}

interface Line {
  startOffset?: number | string
  minMs?: number | string
  Span?: { text?: string }[]
}

function structured(lines: Line[]) {
  return lines.flatMap<LyricLine>(line => {
    const text = line.Span?.map(span => span.text ?? '').join('')
    const offset = Number(line.startOffset ?? line.minMs)
    return text ? [{ text, startSeconds: Number.isFinite(offset) ? offset / 1000 : undefined }] : []
  })
}

export function parseLyrics(raw: string): LyricLine[] {
  const input = raw.trim()
  if (input.startsWith('{')) {
    try {
      const { MediaContainer: container } = JSON.parse(input)
      const lines = container?.Lyrics?.[0]?.Line
      if (Array.isArray(lines)) return structured(lines)
      const value = container?.Metadata?.flatMap((item: { Stream?: { value?: string }[] }) => item.Stream ?? [])
        .find((stream: { value?: string }) => stream.value)?.value
      return typeof value === 'string' ? plain(value) : []
    } catch {
      return []
    }
  }
  if (input.startsWith('<')) {
    return structured(Array.from(input.matchAll(/<Line\b([^>]*)>([\s\S]*?)<\/Line>/g), line => ({
      minMs: /\b(?:minMs|startOffset)="(\d+)"/.exec(line[1])?.[1],
      Span: Array.from(line[2].matchAll(/<Span\b[^>]*\btext="([^"]*)"/g), span => ({ text: unescapeXML(span[1]) })),
    })))
  }
  return plain(input)
}

function plain(input: string): LyricLine[] {
  return input.split(/\r?\n/).flatMap<LyricLine>(line => {
    const text = line.replace(/^(?:\[[^\]]*\])+/, '').trim()
    if (!text) return []
    const times = Array.from(line.matchAll(/\[(\d+):(\d+(?:[.:]\d+)?)\]/g),
      match => Number(match[1]) * 60 + Number(match[2].replace(':', '.')))
    return times.length ? times.map(startSeconds => ({ text, startSeconds })) : [{ text }]
  }).sort((a, b) => a.startSeconds !== undefined && b.startSeconds !== undefined ? a.startSeconds - b.startSeconds : 0)
}

function unescapeXML(text: string) {
  const entities: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }
  return text.replace(/&(#x[\da-f]+|#\d+|amp|lt|gt|quot|apos);/gi, (match, body: string) => {
    if (body[0] !== '#') return entities[body] ?? match
    const value = body[1] === 'x' ? parseInt(body.slice(2), 16) : Number(body.slice(1))
    return value <= 0x10ffff ? String.fromCodePoint(value) : match
  })
}
