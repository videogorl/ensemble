import type { Observable, Unsubscribe } from '../contract'

export class Store<State> implements Observable<State> {
  #state: State
  #listeners = new Set<(state: State) => void>()

  constructor(initial: State) {
    this.#state = initial
  }

  get state() {
    return this.#state
  }

  set(state: State) {
    this.#state = state
    this.#listeners.forEach((listener) => listener(state))
  }

  subscribe(listener: (state: State) => void): Unsubscribe {
    this.#listeners.add(listener)
    listener(this.#state)
    return () => this.#listeners.delete(listener)
  }
}

export const wait = (milliseconds: number) => new Promise<void>((resolve) => setTimeout(resolve, milliseconds))
