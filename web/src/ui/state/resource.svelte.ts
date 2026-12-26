export class Resource<Value> {
  value = $state.raw<Value>()
  loaded = $state(false)
  failed = $state(false)
  #attempt = $state(0)

  constructor(load: () => Promise<Value>) {
    let latest = 0
    let shown = 0
    $effect(() => {
      void this.#attempt
      const request = ++latest
      load().then(
        (value) => {
          if (request < shown) return
          shown = request
          this.value = value
          this.loaded = true
          this.failed = false
        },
        () => {
          if (request === latest) this.failed = true
        },
      )
    })
  }

  retry = () => {
    this.failed = false
    this.#attempt++
  }
}
