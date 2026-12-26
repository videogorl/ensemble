<script lang="ts" generics="Item">
  import ChevronLeft from 'lucide-svelte/icons/chevron-left'
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import type { Snippet } from 'svelte'

  let { title, subtitle, items, key, card }: {
    title: string
    subtitle?: string
    items: Item[]
    key: (item: Item) => string
    card: Snippet<[Item]>
  } = $props()

  const heading = $props.id()
  let rail: HTMLUListElement
  let width = $state(0)
  let start = $state(true)
  let end = $state(false)

  function measure() {
    if (!rail) return
    const scrolled = Math.abs(rail.scrollLeft)
    start = scrolled < 2
    end = scrolled + rail.clientWidth >= rail.scrollWidth - 2
  }

  $effect(() => {
    void width
    void items
    measure()
  })

  function scroll(direction: number) {
    const rtl = getComputedStyle(rail).direction === 'rtl' ? -1 : 1
    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches
    rail.scrollBy({ left: direction * width * rtl, behavior: reduce ? 'instant' : 'smooth' })
  }
</script>

<section aria-labelledby={heading}>
  <header>
    <h2 id={heading}>{title}</h2>
    {#if subtitle}<span class="dim">{subtitle}</span>{/if}
    <div class="arrows">
      <button class="icon-button" aria-label="Scroll {title} backward" disabled={start} onclick={() => scroll(-1)}>
        <ChevronLeft size={20} />
      </button>
      <button class="icon-button" aria-label="Scroll {title} forward" disabled={end} onclick={() => scroll(1)}>
        <ChevronRight size={20} />
      </button>
    </div>
  </header>
  <ul bind:this={rail} bind:clientWidth={width} onscroll={measure} aria-labelledby={heading} role="list">
    {#each items as item (key(item))}<li>{@render card(item)}</li>{/each}
  </ul>
</section>

<style>
  section {
    --tile: clamp(136px, 15vw, 196px);
    min-inline-size: 0;
    padding-block: 10px 17px;
  }

  header {
    display: flex;
    align-items: baseline;
    gap: 10px;
    min-block-size: 42px;
  }

  h2 {
    font-size: var(--text-heading, 1.375rem);
    line-height: 1.2;
    font-weight: 700;
  }

  header span { font-size: var(--text-caption); }

  .arrows {
    display: flex;
    align-self: center;
    margin-inline-start: auto;
    translate: 0 -4px;
  }

  .arrows button:disabled { opacity: 0.25; }

  ul {
    display: grid;
    grid-auto-flow: column;
    grid-auto-columns: var(--tile);
    gap: clamp(12px, 1.5vw, 20px);
    overflow-x: auto;
    overscroll-behavior-inline: contain;
    scroll-snap-type: inline proximity;
    scroll-padding-inline: 4px;
    scrollbar-width: none;
    padding: 4px;
    margin: 0 -4px;
    list-style: none;
  }

  li {
    min-inline-size: 0;
    min-block-size: calc(var(--tile) + 58px);
    scroll-snap-align: start;
  }

  @media (max-width: 767px) {
    .arrows { display: none; }
  }

  @media (prefers-reduced-motion: reduce) {
    ul { scroll-snap-type: none; }
  }
</style>
