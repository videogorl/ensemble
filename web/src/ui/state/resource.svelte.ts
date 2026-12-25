export class Resource<Value> {
  value = $state.raw<Value>()
  loaded = $state(false)
  failed = $state(false)
  #attempt = $state(0)

  constructor(load: () => Promise<Value>) {
    $effect(() => {
      void this.#attempt
      let current = true
      load().then(
        (value) => {
          if (!current) return
          this.value = value
          this.loaded = true
          this.failed = false
        },
        () => {
          if (current) this.failed = true
        },
      )
      return () => {
        current = false
      }
    })
  }

  retry = () => {
    this.failed = false
    this.#attempt++
  }
}
