export function scanOnHold(button: HTMLButtonElement, seek: () => boolean) {
  let threshold: ReturnType<typeof setTimeout> | undefined
  let interval: ReturnType<typeof setInterval> | undefined
  let scanned = false

  function stop() {
    clearTimeout(threshold)
    clearInterval(interval)
  }

  function start(event: PointerEvent) {
    if (!event.isPrimary || event.button !== 0) return
    stop()
    scanned = false
    threshold = setTimeout(() => {
      if (!seek()) return
      scanned = true
      button.setPointerCapture(event.pointerId)
      interval = setInterval(() => { if (!seek()) stop() }, 250)
    }, 350)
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
  return { destroy() { stop(); listeners.abort() } }
}
