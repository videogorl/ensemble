export function sourceAccount(source: string) {
  const [provider, account] = source.split(':', 2)
  return provider === 'plex' && account ? account : undefined
}

export function trackSource(id: string) {
  const separator = id.indexOf('||')
  return separator < 0 ? undefined : id.slice(0, separator)
}

export function trackAccount(id: string) {
  const source = trackSource(id)
  return source ? sourceAccount(source) : undefined
}

export function trackRecordingID(id: string) {
  const source = trackSource(id)
  if (!source) return id
  const [provider, account, server] = source.split(':', 3)
  return provider === 'plex' && account && server ? `plex:${server}${id.slice(source.length)}` : id
}

export const plexServerKey = (accountID: string, serverID: string) => `plex:${accountID}:${serverID}`

export function sourceServerKey(source: string) {
  const [provider, account, server] = source.split(':', 3)
  return provider === 'plex' && account && server ? plexServerKey(account, server) : undefined
}
