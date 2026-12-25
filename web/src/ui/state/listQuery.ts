import type { ListQuery } from '../../lib/contract'

export interface SortOption<Sort> {
  id: Sort
  label: string
  newestFirst?: boolean
}

export function readListQuery<Sort>(parameters: URLSearchParams, options: SortOption<Sort>[]) {
  const option = options.find(({ id }) => id === parameters.get('sort')) ?? options[0]
  const reversed = parameters.has('reverse')
  const query: ListQuery<Sort> = {
    sort: option.id,
    descending: (option.newestFirst ?? false) !== reversed,
    genre: parameters.get('genre') ?? undefined,
    favoritesOnly: parameters.has('favorites'),
  }
  return { query, reversed, filtered: Boolean(query.genre || query.favoritesOnly) }
}
