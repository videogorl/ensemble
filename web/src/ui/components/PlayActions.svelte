<script lang="ts">
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import Play from 'lucide-svelte/icons/play'
  import Radio from 'lucide-svelte/icons/radio'
  import Shuffle from 'lucide-svelte/icons/shuffle'
  import type { Snippet } from 'svelte'
  import { useApp } from '../state/app.svelte'
  import type { MenuGroup } from '../state/overlays.svelte'

  interface Props {
    title: string
    disabled?: boolean
    menu: () => MenuGroup[]
    onplay: () => void
    onshuffle: () => void
    onradio?: () => void
    children?: Snippet
  }

  let { title, disabled = false, menu, onplay, onshuffle, onradio, children }: Props = $props()
  const app = useApp()
</script>

<button class="pill primary" {disabled} onclick={onplay}><Play size={15} fill="currentColor" />Play</button>
<button class="pill" {disabled} onclick={onshuffle}><Shuffle size={15} />Shuffle</button>
{#if onradio}
  <button class="icon-button" {disabled} aria-label="Radio" title="Radio" onclick={onradio}><Radio size={19} /></button>
{/if}
{@render children?.()}
<button
  class="icon-button"
  aria-label="More for {title}"
  aria-haspopup="menu"
  onclick={(event) => app.overlays.openMenu(event, title, menu())}><Ellipsis size={19} /></button
>
