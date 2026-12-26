<script lang="ts">
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import type { Snippet } from 'svelte'
  import { readStored, store } from '../state/stored'

  let { title, children }: { title: string; children: Snippet } = $props()
  const contentID = $props.id()
  const key = $derived(`ensemble.sidebar.${title}`)
  let expanded = $derived(readStored(key, true))

  function toggle() {
    expanded = !expanded
    store(key, expanded)
  }
</script>

<h2>
  <button aria-expanded={expanded} aria-controls={contentID} onclick={toggle}>
    {title}<ChevronRight size={13} strokeWidth={2.4} />
  </button>
</h2>
<div id={contentID} hidden={!expanded}>{@render children()}</div>

<style>
  h2 {
    margin-top: 11px;
    color: var(--dim);
    font-size: var(--text-caption);
  }

  button {
    display: flex;
    gap: 4px;
    align-items: center;
    width: 100%;
    min-height: 26px;
    padding: 0 9px;
    border-radius: 7px;
    font-weight: 600;
  }

  button :global(.lucide) {
    transition: transform 0.18s var(--ease-out);
  }

  button[aria-expanded='true'] :global(.lucide) {
    transform: rotate(90deg);
  }

  button:focus-visible {
    outline-offset: -2px;
  }

  @media (hover: hover) {
    button:hover {
      color: var(--ink);
    }
  }
</style>
