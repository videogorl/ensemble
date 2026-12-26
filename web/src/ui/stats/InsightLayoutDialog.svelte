<script lang="ts">
  import ChevronDown from 'lucide-svelte/icons/chevron-down'
  import ChevronUp from 'lucide-svelte/icons/chevron-up'
  import { insightLabels } from '../../lib/library/statsInsights'
  import Dialog from '../components/Dialog.svelte'
  import Switch from '../components/Switch.svelte'
  import { movedKind, orderedKinds, shownKind, type InsightLayout } from './insightLayout'

  interface Props {
    layout: InsightLayout
    onchange: (layout: InsightLayout) => void
    onclose: () => void
  }

  let { layout, onchange, onclose }: Props = $props()
  const kinds = $derived(orderedKinds(layout))
</script>

<Dialog title="Edit Cards" {onclose}>
  <ul role="list">
    {#each kinds as kind, index (kind)}
      <li>
        <span>{insightLabels[kind]}</span>
        <button class="icon-button" aria-label={`Move ${insightLabels[kind]} up`} disabled={index === 0}
          onclick={() => onchange(movedKind(layout, kind, -1))}><ChevronUp size={18} /></button>
        <button class="icon-button" aria-label={`Move ${insightLabels[kind]} down`} disabled={index === kinds.length - 1}
          onclick={() => onchange(movedKind(layout, kind, 1))}><ChevronDown size={18} /></button>
        <Switch label={`Show ${insightLabels[kind]}`} checked={!layout.hidden.includes(kind)}
          onchange={shown => onchange(shownKind(layout, kind, shown))} />
      </li>
    {/each}
  </ul>
</Dialog>

<style>
  ul { padding: 0; list-style: none; overflow-y: auto; }
  li { display: flex; align-items: center; gap: 4px; min-height: 44px; }
  li span { flex: 1; min-width: 0; }
</style>
