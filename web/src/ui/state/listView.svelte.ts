import { MediaQuery } from 'svelte/reactivity'
import type { ListQuery } from '../../lib/contract'
import type { Router } from './router.svelte'
import { sections } from './sections'
import { readStored, store } from './stored'

const compact = new MediaQuery('(width < 760px)')
const storageKey = 'ensemble.lists'
const choiceNames = ['sort', 'reverse', 'genre', 'favorites', 'singles', 'filter', 'group'] as const

type Choices = Partial<Record<(typeof choiceNames)[number], string>>

export interface SortOption<Sort> {
  id: Sort
  label: string
  descends?: boolean
}

const fold = (text: string) => text.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase()

export const forgetListChoices = () => store(storageKey, undefined)

export class ListView<Sort extends string = string> {
  showIndex = $state<boolean>()
  readonly indexed = $derived.by(() => this.showIndex ?? compact.current)
  readonly #router: Router
  readonly #choices = $derived.by((): Choices => {
    const { query, path } = this.#router
    const linked = choiceNames.filter((name) => query.has(name))
    if (linked.length) return Object.fromEntries(linked.map((name) => [name, query.get(name)]))
    return readStored<Record<string, Choices>>(storageKey, {})[this.storagePath ?? path] ?? {}
  })
  readonly sort = $derived.by(() => this.options.find(({ id }) => id === this.#choices.sort) ?? this.options[0])
  readonly reversed = $derived.by(() => Boolean(this.#choices.reverse))
  readonly genre = $derived.by(() => this.#choices.genre)
  readonly rated = $derived.by(() => this.#choices.favorites === 'disliked' ? 'disliked'
    : this.#choices.favorites ? 'favorite' : undefined)
  readonly hideSingles = $derived.by(() => Boolean(this.#choices.singles))
  readonly group = $derived.by(() => this.#choices.group)
  readonly text = $derived.by(() => this.#choices.filter ?? '')
  readonly filtered = $derived.by(() => Boolean(this.genre || this.rated || this.hideSingles || this.text))
  readonly query = $derived.by((): ListQuery<Sort> => ({
    sort: this.sort.id,
    descending: (this.sort.descends ?? false) !== this.reversed,
    genre: this.genre,
    rated: this.rated,
    hideSingles: this.hideSingles,
  }))

  constructor(router: Router, readonly options: SortOption<Sort>[], private readonly storagePath?: string) {
    this.#router = router
  }

  choose(change: Choices) {
    const choices = { ...this.#choices, ...change }
    const saved = readStored<Record<string, Choices>>(storageKey, {})
    store(storageKey, { ...saved, [this.storagePath ?? this.#router.path]: choices })
    this.#router.setQuery({ ...Object.fromEntries(choiceNames.map((name) => [name, undefined])), ...choices })
  }

  clearFilters() {
    this.choose({ genre: undefined, favorites: undefined, singles: undefined, filter: undefined })
  }

  sectioned<Row>(rows: Row[], enabled: boolean, field: (row: Row) => string | undefined) {
    return enabled && this.indexed ? sections(rows, field, this.reversed) : { rows, index: undefined }
  }

  matching<Row>(rows: Row[], fields: (row: Row) => (string | undefined)[]) {
    const wanted = fold(this.text)
    return wanted ? rows.filter((row) => fields(row).some((field) => field && fold(field).includes(wanted))) : rows
  }
}
