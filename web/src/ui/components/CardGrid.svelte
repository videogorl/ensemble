<script lang="ts" generics="Item extends { id: string }">
  import type { Section } from '../state/sections'
  import type { Snippet } from 'svelte'
  import { MediaQuery } from 'svelte/reactivity'
  import Collection from './Collection.svelte'

  interface Props {
    sections?: Section[]
    items: Item[]
    label: string
    card: Snippet<[item: Item, tabindex: 0 | -1]>
  }

  let { sections, items, label, card }: Props = $props()
  const compact = new MediaQuery('(max-width: 767px)')
</script>

<Collection
  {sections}
  {items}
  {label}
  key={(item) => item.id}
  minCellWidth={compact.current ? 136 : 160}
  columnGap={16}
  rowGap={14}
  cellHeight={(width) => width + (compact.current ? 70 : 62)}
>
  {#snippet cell(item, _index, tabindex)}{@render card(item, tabindex)}{/snippet}
</Collection>
