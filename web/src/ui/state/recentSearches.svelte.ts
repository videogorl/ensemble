import { readStored, store } from './stored'

const storageKey = 'ensemble.searches'
const kept = 5

const overlaps = (a: string, b: string) => {
  const [first, second] = [a.toLocaleLowerCase(), b.toLocaleLowerCase()]
  return first.includes(second) || second.includes(first)
}

export class RecentSearches {
  all = $state.raw(readStored<string[]>(storageKey, []))

  #save(searches: string[]) {
    this.all = searches
    store(storageKey, searches.length ? searches : undefined)
  }

  add(text: string) {
    const similar = this.all.find((search) => overlaps(search, text))
    const longest = similar && similar.length > text.length ? similar : text
    this.#save([longest, ...this.all.filter((search) => search !== similar)].slice(0, kept))
  }

  remove(text: string) {
    this.#save(this.all.filter((search) => search !== text))
  }

  clear() {
    this.#save([])
  }
}
