import type { Observable } from '../contract'

export interface MutableObservable<State> extends Observable<State> {
  set(next: State): void
  update(transform: (current: State) => State): void
}

export function createObservable<State>(initial: State): MutableObservable<State> {
  let current = initial
  const listeners = new Set<(state: State) => void>()

  return {
    get state() {
      return current
    },
    subscribe(listener) {
      listeners.add(listener)
      listener(current)
      return () => {
        listeners.delete(listener)
      }
    },
    set(next) {
      if (Object.is(current, next)) return
      current = next
      for (const listener of listeners) {
        listener(current)
      }
    },
    update(transform) {
      this.set(transform(current))
    },
  }
}
