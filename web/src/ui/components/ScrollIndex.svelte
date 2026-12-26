<script lang="ts">
  import type { Section } from '../state/sections'

  let { label, sections, jump }: { label: string; sections: Section[]; jump(index: number): void } = $props()
  let bar: HTMLElement
  let active = $state(0)
  let dragging: number | undefined

  function select(event: PointerEvent) {
    const { top, height } = bar.getBoundingClientRect()
    const position = Math.floor((event.clientY - top) / height * sections.length)
    const index = Math.max(0, Math.min(sections.length - 1, position))
    if (dragging === index) return
    dragging = active = index
    jump(sections[index].offset)
  }

  function navigate(event: KeyboardEvent, index: number) {
    const last = sections.length - 1
    const keys: Record<string, number> = { Home: 0, End: last, ArrowDown: Math.min(last, index + 1), ArrowUp: Math.max(0, index - 1) }
    const next = keys[event.key] ?? sections.findIndex(section => section.letter === event.key.toUpperCase())
    if (next < 0 || event.altKey || event.ctrlKey || event.metaKey) return
    event.preventDefault()
    active = next
    bar.querySelectorAll('button')[next].focus()
  }
</script>

<nav aria-label="{label} index" bind:this={bar}>
  {#each sections as section, index (section.letter)}
    <button
      aria-label="Jump to {section.letter}"
      tabindex={index === Math.min(active, sections.length - 1) ? 0 : -1}
      onkeydown={event => navigate(event, index)}
      onpointerdown={event => {
        if (event.button !== 0 || !event.isPrimary) return
        event.preventDefault()
        event.currentTarget.setPointerCapture(event.pointerId)
        select(event)
      }}
      onpointermove={event => {
        if (event.currentTarget.hasPointerCapture(event.pointerId)) select(event)
      }}
      onlostpointercapture={() => (dragging = undefined)}
      onclick={event => { if (event.detail === 0) jump(section.offset) }}
    >{section.letter}</button>
  {/each}
</nav>

<style>
  nav {
    position: fixed;
    z-index: 3;
    inset: var(--header-height) env(safe-area-inset-right) var(--player-clearance) var(--index-left, auto);
    display: flex;
    flex-direction: column;
    width: 24px;
    height: fit-content;
    max-height: calc(100dvh - var(--header-height) - var(--player-clearance));
    margin-block: auto;
    touch-action: none;
    user-select: none;
  }

  button {
    min-height: 0;
    height: 18px;
    color: var(--accent-text);
    font-size: var(--text-caption);
    font-weight: 700;
    line-height: 1;
    outline-offset: -2px;
    border-radius: 6px;
  }

  button:is(:hover, :focus-visible) { background: var(--fill-strong); }
</style>
