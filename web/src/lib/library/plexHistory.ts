import type { Listen } from './stats'
import { validScope, type PlexServer } from './plex'

export async function readPlexHistory(
  server: PlexServer, source: string, section: string, start: number, end: number,
  visit: (listen: Listen, historyKey: string) => void, expectedAccount?: number,
) {
  const owned = server.resource.owned === true
  const account = owned ? 1 : expectedAccount
  if (account === undefined || !Number.isSafeInteger(account) || account < 1) throw new Error('Plex didn’t identify the history account.')
  let offset = 0
  let total: number | undefined
  const seen = new Set<string>()
  do {
    const page = await server.container('/status/sessions/history/all', {
      sort: 'viewedAt:asc', librarySectionID: section, 'viewedAt>': String(Math.floor(start)), 'viewedAt<': String(Math.ceil(end)),
      accountID: String(account),
      'X-Plex-Container-Start': String(offset), 'X-Plex-Container-Size': '200',
    }, { retry: false, keepAddress: true })
    const rows = page.Metadata ?? []
    if (page.Directory || page.size !== rows.length || rows.length > 200 || !Number.isSafeInteger(page.totalSize)
      || (total !== undefined && page.totalSize !== total) || (page.offset ?? offset) !== offset
      || offset + rows.length > page.totalSize! || (!rows.length && offset !== page.totalSize)
      || page.totalSize! > 100_000) throw new Error('Plex returned incomplete play history.')
    total = page.totalSize
    for (const row of rows) {
      if (!row || !Number.isSafeInteger(row.accountID)) throw new Error('Plex didn’t identify the history account.')
      if (owned && row.accountID !== 1) continue
      if (row.accountID !== account) throw new Error('Plex returned play history for another account.')
      if (row.type !== 'track' || (row.librarySectionID != null && String(row.librarySectionID) !== section)) continue
      if (typeof row.historyKey !== 'string' || !row.historyKey || !Number.isSafeInteger(row.viewedAt)
        || seen.has(row.historyKey)) throw new Error('Plex returned inconsistent play history.')
      seen.add(row.historyKey)
      if (row.viewedAt! >= start && row.viewedAt! < end) {
        visit({
          at: row.viewedAt!, source, track: validScope(row.ratingKey) ? row.ratingKey : undefined,
          title: text(row.title), artist: text(row.grandparentTitle), album: text(row.parentTitle), plays: 1,
        }, row.historyKey)
      }
    }
    offset += rows.length
  } while (offset < total!)
  return account
}

function text(value: unknown) { return typeof value === 'string' ? value : undefined }
