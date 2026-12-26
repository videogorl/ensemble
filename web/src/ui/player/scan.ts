export function scanOnHold(seek: () => boolean) {
  return (button: HTMLButtonElement) => {
    let frame = 0
    let scanned = false

    function stop() {
      cancelAnimationFrame(frame)
    }

    function start(event: PointerEvent) {
      if (!event.isPrimary || event.button !== 0) return
      stop()
      scanned = false
      let next = performance.now() + 350
      function advance(now: number) {
        if (now >= next) {
          if (!seek()) return
          if (!scanned) button.setPointerCapture(event.pointerId)
          scanned = true
          next = now + 250
        }
        frame = requestAnimationFrame(advance)
      }
      frame = requestAnimationFrame(advance)
    }

    function suppressSkip(event: MouseEvent) {
      if (!scanned || event.detail === 0) return
      scanned = false
      event.stopImmediatePropagation()
    }

    const listeners = new AbortController()
    const options = { signal: listeners.signal }
    button.addEventListener('pointerdown', start, options)
    button.addEventListener('pointerleave', stop, options)
    button.addEventListener('pointerup', stop, options)
    button.addEventListener('pointercancel', stop, options)
    button.addEventListener('lostpointercapture', stop, options)
    button.addEventListener('click', suppressSkip, { ...options, capture: true })
    window.addEventListener('blur', stop, options)
    return () => {
      stop()
      listeners.abort()
    }
  }
}
