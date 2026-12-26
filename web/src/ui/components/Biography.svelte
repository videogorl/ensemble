<script lang="ts">
  let { text }: { text: string } = $props()
  let expanded = $state(false)
  let paragraph = $state<HTMLElement>()
  let width = $state(0)
  let overflows = $state(false)

  $effect(() => {
    void text
    if (!width || !paragraph || expanded) return
    const clamped = paragraph.clientHeight
    paragraph.classList.add('expanded')
    overflows = paragraph.clientHeight > clamped + 1
    paragraph.classList.remove('expanded')
  })
</script>

<div class="biography" bind:clientWidth={width}>
  <p class={['dim', { expanded }]} bind:this={paragraph}>{text}</p>
  {#if overflows || expanded}
    <button aria-expanded={expanded} onclick={() => (expanded = !expanded)}>{expanded ? 'Less' : 'More'}</button>
  {/if}
</div>

<style>
  .biography {
    max-width: 68ch;
  }

  p {
    display: -webkit-box;
    overflow: hidden;
    white-space: pre-line;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 3;
    line-clamp: 3;
  }

  p.expanded {
    display: block;
    -webkit-line-clamp: none;
    line-clamp: none;
  }

  button {
    min-height: 32px;
    color: var(--accent-text);
    font-weight: 600;
  }
</style>
