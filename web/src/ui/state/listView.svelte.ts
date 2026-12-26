import type { ListQuery } from '../../lib/contract'
import type { Router } from './router.svelte'
import { readStored, store } from './stored'

const storageKey = 'ensemble.lists'
const choiceNames = ['sort', 'reverse', 'genre', 'favorites', 'filter'] as const

type Choices = Partial<Record<(typeof choiceNames)[number], string>>

export interface SortOption<Sort> {
  id: Sort
  label: string
  descends?: boolean
}

const fold = (text: string) => text.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase()

export const forgetListChoices = () => store(storageKey, undefined)

export class ListView<Sort extends string = string> {
  readonly #router: Router
  readonly #choices = $derived.by((): Choices => {
    const { query, path } = this.#router
    const linked = choiceNames.filter((name) => query.has(name))
    if (linked.length) return Object.fromEntries(linked.map((name) => [name, query.get(name)]))
    return readStored<Record<string, Choices>>(storageKey, {})[path] ?? {}
  })
  readonly sort = $derived.by(() => this.options.find(({ id }) => id === this.#choices.sort) ?? this.options[0])
  readonly reversed = $derived.by(() => Boolean(this.#choices.reverse))
  readonly genre = $derived.by(() => this.#choices.genre)
  readonly favoritesOnly = $derived.by(() => Boolean(this.#choices.favorites))
  readonly text = $derived.by(() => this.#choices.filter ?? '')
  readonly filtered = $derived.by(() => Boolean(this.genre || this.favoritesOnly || this.text))
  readonly query = $derived.by((): ListQuery<Sort> => ({
    sort: this.sort.id,
    descending: (this.sort.descends ?? false) !== this.reversed,
    genre: this.genre,
    favoritesOnly: this.favoritesOnly,
  }))

  constructor(router: Router, readonly options: SortOption<Sort>[]) {
    this.#router = router
  }

  choose(change: Choices) {
    const choices = { ...this.#choices, ...change }
    const saved = readStored<Record<string, Choices>>(storageKey, {})
    store(storageKey, { ...saved, [this.#router.path]: choices })
    this.#router.setQuery({ ...Object.fromEntries(choiceNames.map((name) => [name, undefined])), ...choices })
  }

  clearFilters() {
    this.choose({ genre: undefined, favorites: undefined, filter: undefined })
  }

  matching<Row>(rows: Row[], fields: (row: Row) => (string | undefined)[]) {
    const wanted = fold(this.text)
    return wanted ? rows.filter((row) => fields(row).some((field) => field && fold(field).includes(wanted))) : rows
  }
}
