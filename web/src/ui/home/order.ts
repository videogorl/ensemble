export const yourStatsID = 'local.yourWeek'

export function homeOrder<S extends { id: string }>(shelves: S[], saved: string[]): S[] {
  const byID = new Map(shelves.map(shelf => [shelf.id, shelf]))
  const ids = new Set(saved.includes(yourStatsID) ? saved : [yourStatsID, ...saved])
  const ordered = [...ids].flatMap(id => {
    const shelf = byID.get(id)
    return shelf ? [shelf] : []
  })
  return [...ordered, ...shelves.filter(({ id }) => !ids.has(id))]
}

export function rememberHomeOrder(previous: string[], visible: string[]) {
  const next = new Set(visible)
  const remaining = visible.values()
  return [...previous.map(id => next.has(id) ? remaining.next().value! : id), ...remaining]
}
