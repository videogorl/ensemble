import { PlexError, type PlexServer } from './plex'

export async function loadTrackRadio(server: PlexServer, ratingKey: string) {
  const station = crypto.randomUUID()
  const key = encodeURIComponent(ratingKey)
  const uri = `server://${server.id}/com.plexapp.plugins.library/library/metadata/${key}/station/${station}?type=10&includeSharedContent=1&maxDegreesOfSeparation=-1`
  const response = await server.container('/playQueues', { type: 'audio', uri }, { method: 'POST', retry: false })
    .catch(error => {
      if (error instanceof PlexError && (error.status === 404 || error.status === 501)) return undefined
      throw error
    })
  return (response?.Metadata ?? []).flatMap(item => item.ratingKey && item.ratingKey !== ratingKey
    ? [{ ratingKey: item.ratingKey, sectionID: item.librarySectionID }] : [])
}
