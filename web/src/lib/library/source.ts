export function sourceAccount(source: string) {
  const [provider, account] = source.split(':', 2)
  return provider === 'plex' && account ? account : undefined
}

export function trackAccount(id: string) {
  const separator = id.indexOf('||')
  return separator < 0 ? undefined : sourceAccount(id.slice(0, separator))
}

export const plexServerKey = (accountID: string, serverID: string) => `plex:${accountID}:${serverID}`

export function sourceServerKey(source: string) {
  const [provider, account, server] = source.split(':', 3)
  return provider === 'plex' && account && server ? plexServerKey(account, server) : undefined
}
