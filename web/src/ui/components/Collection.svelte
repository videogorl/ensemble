<script lang="ts" generics="Item">
  import { tick, type Snippet } from 'svelte'
  import type { Section } from '../state/sections'
  import ScrollIndex from './ScrollIndex.svelte'

  interface Props {
    sections?: Section[]
    items: Item[]
    key: (item: Item, index: number) => string
    label: string
    cellHeight: (cellWidth: number) => number
    minCellWidth?: number
    columnGap?: number
    rowGap?: number
    cell: Snippet<[item: Item, index: number, tabindex: 0 | -1]>
  }

  let { items, key, label, sections, cellHeight, minCellWidth, columnGap = 0, rowGap = 0, cell }: Props = $props()

  const overscanRows = 6
  const textScale = parseFloat(getComputedStyle(document.documentElement).fontSize) / 16

  let root = $state<HTMLElement>()
  let width = $state(0)
  let distanceAbove = $state(0)
  let viewportHeight = $state(innerHeight)
  let lastFocused = $state(0)
  let holdsFocus = $state(false)

  const columns = $derived(
    minCellWidth ? Math.max(1, Math.floor((width + columnGap) / (minCellWidth * textScale + columnGap))) : 1,
  )
  const cellWidth = $derived((width - columnGap * (columns - 1)) / columns)
  const height = $derived(cellHeight(cellWidth) * (minCellWidth ? 1 : textScale))
  const stride = $derived(height + rowGap)
  const rowCount = $derived(Math.ceil(items.length / columns))
  const firstRow = $derived(Math.min(rowCount, Math.max(0, Math.floor(distanceAbove / stride) - overscanRows)))
  const endRow = $derived(
    Math.max(firstRow, Math.min(rowCount, Math.ceil((distanceAbove + viewportHeight) / stride) + overscanRows)),
  )
  const activeIndex = $derived(Math.min(lastFocused, items.length - 1))
  const visible = $derived.by(() => {
    if (!width) return []
    const first = firstRow * columns
    const end = Math.min(items.length, endRow * columns)
    const indexes = Array.from({ length: end - first }, (_, offset) => first + offset)
    if (holdsFocus && activeIndex < first) indexes.unshift(activeIndex)
    if (holdsFocus && activeIndex >= end) indexes.push(activeIndex)
    return indexes
  })
  const tabStop = $derived(visible.includes(activeIndex) ? activeIndex : visible.find((index) => index >= firstRow * columns))

  function measure() {
    if (!root) return
    distanceAbove = -root.getBoundingClientRect().top
    viewportHeight = innerHeight
  }

  $effect(() => {
    void [width, items]
    measure()
  })

  export const offsetOf = (index: number) => Math.floor(index / columns) * stride

  export async function focusItem(index: number, block: ScrollLogicalPosition = 'nearest') {
    lastFocused = Math.max(0, Math.min(items.length - 1, index))
    holdsFocus = true
    await tick()
    const target = root?.querySelector<HTMLElement>(`[data-index="${activeIndex}"]`)
    target?.scrollIntoView({ block })
    target?.querySelector<HTMLElement>('[data-primary]')?.focus({ preventScroll: true })
  }

  function handleKeydown(event: KeyboardEvent) {
    if (event.metaKey || event.ctrlKey || event.altKey) return
    const page = Math.max(1, Math.floor((viewportHeight * 0.8) / stride)) * columns
    const steps: Record<string, number> = {
      ArrowDown: columns,
      ArrowUp: -columns,
      PageDown: page,
      PageUp: -page,
      Home: -items.length,
      End: items.length,
      ...(columns > 1 ? { ArrowRight: 1, ArrowLeft: -1 } : {}),
    }
    const step = steps[event.key]
    if (!step) return
    event.preventDefault()
    const target = activeIndex + step
    if (Math.abs(step) === columns && columns > 1 && target < 0) return
    void focusItem(target)
  }

  function handleFocusIn(event: FocusEvent) {
    const index = (event.target as HTMLElement).closest<HTMLElement>('[data-index]')?.dataset.index
    if (index === undefined) return
    lastFocused = Number(index)
    holdsFocus = true
  }

  function handleFocusOut() {
    queueMicrotask(() => (holdsFocus = root?.contains(document.activeElement) ?? false))
  }

  function rovingFocus(list: HTMLElement) {
    list.addEventListener('keydown', handleKeydown)
    list.addEventListener('focusin', handleFocusIn)
    list.addEventListener('focusout', handleFocusOut)
  }
</script>

<svelte:window onscrollcapture={measure} onresize={measure} />

{#if sections?.length}
  <ScrollIndex {label} {sections} jump={index => focusItem(index, 'start')} />
{/if}
<div
  class={['collection', { indexed: sections?.length }]}
  role="list"
  aria-label={label}
  bind:this={root}
  bind:clientWidth={width}
  style:height="{Math.max(0, rowCount * stride - rowGap)}px"
  {@attach rovingFocus}
>
  {#each visible as index (key(items[index], index))}
    <div
      class="cell"
      role="listitem"
      aria-setsize={items.length}
      aria-posinset={index + 1}
      data-index={index}
      style:top="{Math.floor(index / columns) * stride}px"
      style:left="{(index % columns) * (cellWidth + columnGap)}px"
      style:width="{cellWidth}px"
      style:height="{height}px"
    >
      {@render cell(items[index], index, index === tabStop ? 0 : -1)}
    </div>
  {/each}
</div>

<style>
  .collection {
    position: relative;
    container-type: inline-size;
  }

  .indexed { margin-right: max(0px, calc(24px - var(--gutter))); }

  .cell {
    position: absolute;
    scroll-margin-block: var(--collection-inset, calc(var(--header-height) + 8px) var(--player-clearance));
  }
</style>
