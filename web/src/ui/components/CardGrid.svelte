<script lang="ts" generics="Item extends { id: string }">
  import type { Snippet } from 'svelte'
  import Collection from './Collection.svelte'

  interface Props {
    items: Item[]
    label: string
    card: Snippet<[item: Item, tabindex: 0 | -1]>
  }

  let { items, label, card }: Props = $props()

  const compact = matchMedia('(max-width: 767px)')
  let isCompact = $state(compact.matches)
  $effect(() => {
    const update = () => (isCompact = compact.matches)
    compact.addEventListener('change', update)
    return () => compact.removeEventListener('change', update)
  })
</script>

<Collection
  {items}
  {label}
  key={(item) => item.id}
  minCellWidth={isCompact ? 136 : 160}
  columnGap={16}
  rowGap={14}
  cellHeight={(width) => width + (isCompact ? 70 : 62)}
>
  {#snippet cell(item, _index, tabindex)}{@render card(item, tabindex)}{/snippet}
</Collection>
