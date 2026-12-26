<script lang="ts">
  import ArrowDown from 'lucide-svelte/icons/arrow-down'
  import ArrowUp from 'lucide-svelte/icons/arrow-up'
  import Dialog from '../components/Dialog.svelte'
  import { homeOrder } from './order'

  interface Entry { id: string; title: string; server?: string }
  let { defaults, saved, onclose, onsave }: {
    defaults: Entry[]
    saved: string[]
    onclose: () => void
    onsave: (order: string[] | undefined) => void
  } = $props()
  const startingOrder = () => homeOrder(defaults, saved)
  let draft = $state.raw(startingOrder())
  let reset = $state(false)
  let announcement = $state('')

  function move(index: number, direction: number) {
    const to = index + direction
    if (to < 0 || to >= draft.length) return
    const next = [...draft]
    const [shelf] = next.splice(index, 1)
    next.splice(to, 0, shelf)
    draft = next
    reset = false
    announcement = `${shelf.title}, position ${to + 1} of ${draft.length}.`
  }

  function restore() {
    draft = [...defaults]
    reset = true
    announcement = 'Default shelf order restored.'
  }
</script>

<Dialog title="Edit Home Shelves" {onclose}>
  <ol aria-label="Shelf order">
    {#each draft as shelf, index (shelf.id)}
      {const label = $derived(shelf.server ? `${shelf.title}, ${shelf.server}` : shelf.title)}
      <li>
        <span class="title">{shelf.title}{#if shelf.server}<small class="dim">{shelf.server}</small>{/if}</span>
        <button class="icon-button" aria-label={`Move ${label} up`} aria-disabled={index === 0}
          onclick={() => move(index, -1)}><ArrowUp size={18} /></button>
        <button class="icon-button" aria-label={`Move ${label} down`} aria-disabled={index === draft.length - 1}
          onclick={() => move(index, 1)}><ArrowDown size={18} /></button>
      </li>
    {/each}
  </ol>
  <span class="sr-only" role="status">{announcement}</span>
  <form method="dialog" onsubmit={() => onsave(reset ? undefined : draft.map(({ id }) => id))}>
    <button class="pill" type="button" onclick={restore}>Reset Order</button>
    <button class="pill primary" type="submit">Done</button>
  </form>
</Dialog>

<style>
  ol { padding-inline-start: 24px; margin-block: 0 12px; overflow: auto; }
  li { padding: 4px 0 4px 2px; border-bottom: 1px solid var(--line); }
  .title { display: inline-flex; vertical-align: middle; width: calc(100% - 100px); flex-direction: column; overflow-wrap: anywhere; }
  .icon-button { width: 44px; height: 44px; display: inline-grid; vertical-align: middle; }
  button[aria-disabled='true'] { opacity: 0.35; cursor: default; }
  form { display: flex; gap: 8px; justify-content: space-between; }
</style>
