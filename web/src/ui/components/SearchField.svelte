<script lang="ts">
  import Search from 'lucide-svelte/icons/search'
  import X from 'lucide-svelte/icons/x'

  interface Props {
    label: string
    value: string
    autofocus?: boolean
    onsearch: (text: string) => void
  }

  let { label, value, autofocus = false, onsearch }: Props = $props()
  const typingPause = 160
  let input = $state<HTMLInputElement>()
  let text = $derived(value)

  $effect(() => {
    const settled = text.trim()
    if (settled === value) return
    const timer = setTimeout(() => onsearch(settled), typingPause)
    return () => clearTimeout(timer)
  })

  $effect(() => {
    if (autofocus) input?.focus()
  })

  function clear() {
    text = ''
    input?.focus()
  }
</script>

<div class="field" role="search">
  <Search size={17} />
  <input
    bind:this={input}
    bind:value={text}
    type="text"
    inputmode="search"
    enterkeyhint="search"
    autocomplete="off"
    autocapitalize="off"
    spellcheck="false"
    aria-label={label}
    placeholder={label}
    data-search={autofocus || undefined}
  />
  {#if text}<button class="icon-button" aria-label="Clear search" onclick={clear}><X size={16} /></button>{/if}
</div>

<style>
  .icon-button {
    margin-right: -10px;
  }
</style>
