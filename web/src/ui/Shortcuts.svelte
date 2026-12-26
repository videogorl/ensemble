<script lang="ts">
  import { useApp } from './state/app.svelte'
  import { paths } from './state/paths'

  const app = useApp()

  const isTyping = (target: Element) => target.matches('input:not([type=range]), textarea')
  const usesSpace = (target: Element) => target.matches('button:not([data-primary]), input[type=radio], select')

  function focusSearch() {
    const field = document.querySelector<HTMLElement>('main [data-search]')
    if (field && !app.router.nowPlayingOpen) field.focus()
    else app.router.go(paths.search)
  }

  function handleKeydown(event: KeyboardEvent) {
    if (!(event.target instanceof Element) || app.overlays.menu || document.querySelector('dialog[open]')) return
    const command = event.metaKey || event.ctrlKey
    if (command && !event.shiftKey && !event.altKey && event.key.toLowerCase() === 'f') {
      event.preventDefault()
      focusSearch()
      return
    }
    if (command || event.altKey || isTyping(event.target)) return
    if (event.key === '/') {
      event.preventDefault()
      focusSearch()
    } else if (event.key === 'Escape') {
      app.router.closeNowPlaying()
    } else if (event.key === ' ' && !usesSpace(event.target) && app.currentTrack) {
      event.preventDefault()
      if (!event.repeat) app.services.player.toggle()
    }
  }

  function keepRowFromPlaying(event: KeyboardEvent) {
    if (event.key === ' ' && event.target instanceof Element && event.target.matches('button[data-primary]')) {
      event.preventDefault()
    }
  }
</script>

<svelte:window onkeydown={handleKeydown} onkeyup={keepRowFromPlaying} />
