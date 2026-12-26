<script lang="ts">
  import InfinityIcon from 'lucide-svelte/icons/infinity'
  import { firstFutureAutoplay } from '../../lib/player/queue'
  import ListPlus from 'lucide-svelte/icons/list-plus'
  import GripVertical from 'lucide-svelte/icons/grip-vertical'
  import { tick } from 'svelte'
  import Collection from '../components/Collection.svelte'
  import TrackItem from '../components/TrackItem.svelte'
  import type { QueueEntry } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'

  const rowHeight = 54
  const edgeZone = 60
  const app = useApp()
  const { player } = app.services

  let scroller = $state<HTMLElement>()
  let showsHistory = $state(false)
  let list = $state<ReturnType<typeof Collection<QueueEntry>>>()
  let drag = $state<{ entryID: string; from: number; startY: number; startScroll: number; pointerY: number; scrolled: number }>()

  const offset = $derived(showsHistory ? 0 : app.player.index)
  const entries = $derived(
    showsHistory ? app.player.queue.slice(0, app.player.index).reverse() : app.player.queue.slice(app.player.index),
  )
  const boundary = $derived(showsHistory ? entries.length : firstFutureAutoplay(entries, 0))
  const queued = $derived(entries.slice(0, boundary))
  const continuation = $derived(entries.slice(boundary))

  function saveQueue() {
    const ids = [...new Set(app.player.queue.map(({ track }) => track.id))]
    app.overlays.addingToPlaylist = { title: 'Save Queue as Playlist', queue: true, trackIDs: async () => ids }
  }

  const upcoming = $derived(app.player.queue.length - app.player.index - 1)
  const travel = $derived(drag ? drag.pointerY - drag.startY + drag.scrolled : 0)
  const target = $derived(
    drag ? Math.max(1, Math.min(queued.length - 1, drag.from + Math.round(travel / rowHeight))) : undefined,
  )

  function shift(index: number) {
    if (!drag || target === undefined) return 0
    if (index === drag.from) return travel
    if (index > drag.from && index <= target) return -rowHeight
    if (index < drag.from && index >= target) return rowHeight
    return 0
  }

  function startDrag(event: PointerEvent, entry: QueueEntry, index: number) {
    if (event.button !== 0) return
    event.preventDefault()
    const handle = event.currentTarget as HTMLElement
    handle.focus({ preventScroll: true })
    handle.setPointerCapture(event.pointerId)
    drag = {
      entryID: entry.entryID,
      from: index,
      startY: event.clientY,
      startScroll: scroller?.scrollTop ?? 0,
      pointerY: event.clientY,
      scrolled: 0,
    }
    requestAnimationFrame(scrollNearEdges)
  }

  function scrollNearEdges() {
    if (!drag || !scroller) return
    const box = scroller.getBoundingClientRect()
    const above = box.top + edgeZone - drag.pointerY
    const below = drag.pointerY - (box.bottom - edgeZone)
    if (above > 0) scroller.scrollTop -= above / 5
    if (below > 0) scroller.scrollTop += below / 5
    drag.scrolled = scroller.scrollTop - drag.startScroll
    requestAnimationFrame(scrollNearEdges)
  }

  function finishDrag() {
    if (drag && target !== undefined && target !== drag.from) player.move(drag.entryID, offset + target)
    drag = undefined
  }

  async function moveWithKeyboard(event: KeyboardEvent, entry: QueueEntry, index: number) {
    const step = event.key === 'ArrowUp' ? -1 : event.key === 'ArrowDown' ? 1 : 0
    if (!step) return
    event.preventDefault()
    event.stopPropagation()
    const destination = index + step
    if (destination < 1 || destination >= queued.length) return
    player.move(entry.entryID, offset + destination)
    await tick()
    await list?.focusItem(destination)
    document.getElementById(`move-${entry.entryID}`)?.focus({ preventScroll: true })
    app.overlays.announcement = `${entry.track.title}, ${destination} of ${upcoming}`
  }

  function menu(entry: QueueEntry, isCurrent: boolean) {
    return app.trackMenu(entry.track, {
      play: () => (isCurrent ? player.toggle() : player.jump(entry.entryID)),
      onremove: isCurrent ? undefined : { label: 'Remove from Queue', run: () => player.remove(entry.entryID) },
    })
  }
</script>

<header>
  <button class="chip" aria-pressed={!showsHistory} onclick={() => (showsHistory = false)}>Queue</button>
  <button class="chip" aria-pressed={showsHistory} onclick={() => (showsHistory = true)}>History</button>
  <span class="dim" title={app.player.refiningShuffle ? 'Finding similar songs…' : undefined}>
    {showsHistory ? '' : app.player.refiningShuffle ? 'Finding similar songs…' : `${count(upcoming, 'song')} next`}
  </span>
  {#if app.player.refiningShuffle}<span class="visually-hidden" role="status">Finding similar songs…</span>{/if}
  {#if !showsHistory}
    <button
      class={['icon-button', { enabled: app.player.autoplay }]}
      aria-label="Autoplay"
      aria-pressed={app.player.autoplay}
      title="Autoplay"
      onclick={() => player.setAutoplay(!app.player.autoplay)}
    ><InfinityIcon size={20} /></button>
  {/if}
  {#if !showsHistory && app.player.queue.length}
    <button class="icon-button" aria-label="Save Queue as Playlist" title="Save Queue as Playlist" onclick={saveQueue}>
      <ListPlus size={18} />
    </button>
  {/if}
  {#if !showsHistory && upcoming > 0}
    <button class="chip" onclick={() => player.clearUpcoming()}>Clear</button>
  {/if}
</header>

<div class="rows" bind:this={scroller}>
  {#if queued.length}
    <Collection
      bind:this={list}
      items={queued}
      key={(entry) => entry.entryID}
      label={showsHistory ? 'History' : 'Queue'}
      cellHeight={() => rowHeight}
    >
      {#snippet cell(entry, index, tabindex)}
        {const isCurrent = $derived(!showsHistory && index === 0)}
        <div
          class={['entry', { lifted: drag?.entryID === entry.entryID, settling: drag && drag.entryID !== entry.entryID }]}
          style:transform={drag ? `translateY(${shift(index)}px)` : undefined}
        >
          <TrackItem
            track={entry.track}
            {tabindex}
            lead="artwork"
            layout="stacked"
            playing={isCurrent}
            onplay={() => (isCurrent ? player.toggle() : player.jump(entry.entryID))}
            menu={() => menu(entry, isCurrent)}
          >
            {#snippet accessory()}
              {#if !showsHistory && !isCurrent}
                <button
                  id="move-{entry.entryID}"
                  class="handle icon-button"
                  {tabindex}
                  aria-label="Move {entry.track.title}. Use the up and down arrow keys."
                  onpointerdown={(event) => startDrag(event, entry, index)}
                  onpointermove={(event) => drag && (drag.pointerY = event.clientY)}
                  onpointerup={finishDrag}
                  onpointercancel={() => (drag = undefined)}
                  onkeydown={(event) => moveWithKeyboard(event, entry, index)}
                >
                  <GripVertical size={17} />
                </button>
              {:else if isCurrent}
                <span class="handle-space"></span>
              {/if}
            {/snippet}
          </TrackItem>
        </div>
      {/snippet}
    </Collection>
  {:else if showsHistory}
    <p class="empty dim">Songs you’ve played show up here.</p>
  {/if}
  {#if continuation.length}
    <section aria-label="Autoplay">
      <h3><InfinityIcon size={16} /> Autoplay</h3>
      <Collection
        items={continuation}
        key={(entry) => entry.entryID}
        label="Autoplay songs"
        cellHeight={() => rowHeight}
      >
        {#snippet cell(entry, _, tabindex)}
          <TrackItem
            track={entry.track}
            {tabindex}
            lead="artwork"
            layout="stacked"
            onplay={() => player.jump(entry.entryID)}
            menu={() => menu(entry, false)}
          >
            {#snippet accessory()}<span class="handle-space"></span>{/snippet}
          </TrackItem>
        {/snippet}
      </Collection>
    </section>
  {/if}
  {#if !showsHistory && app.player.autoplayNotice}
    <p class="empty dim" role="status">{app.player.autoplayNotice}</p>
  {:else if !showsHistory && upcoming === 0}
    <p class="empty dim">Nothing plays next. Use ⋯ on a song or album to add it.</p>
  {/if}
</div>

<style>
  header {
    display: flex;
    gap: 8px;
    align-items: center;
    padding-bottom: 10px;
  }

  header .dim {
    flex: 1;
    overflow: hidden;
    text-align: right;
    white-space: nowrap;
  }

  .rows {
    flex: 1;
    min-height: 0;
    overflow: auto;
    overscroll-behavior: contain;
  }

  .entry {
    position: relative;
    height: 100%;
  }

  .settling {
    transition: transform 0.18s var(--ease-out);
  }

  .lifted {
    z-index: 2;
    border-radius: 10px;
    background: #4a4a4e;
    box-shadow: var(--shadow-raised);
  }

  .handle-space {
    width: var(--control);
  }

  .handle {
    position: relative;
    z-index: 1;
    cursor: grab;
    touch-action: none;
  }

  .handle:active {
    cursor: grabbing;
  }

  @media (max-width: 767px) {
    header {
      flex-wrap: wrap;
      gap: 4px;
    }

    header .chip {
      padding-inline: 10px;
    }

    header .dim {
      visibility: hidden;
      min-width: 0;
      margin-left: -4px;
    }

    .handle,
    .handle-space {
      width: 32px;
    }
  }

  .enabled {
    color: var(--accent-text);
    background: var(--fill-strong);
  }

  section {
    border-top: 1px solid var(--line);
    margin-top: 8px;
    padding-top: 10px;
  }

  h3 {
    display: flex;
    align-items: center;
    gap: 6px;
    margin: 0 0 6px 10px;
    font-size: var(--text-caption);
  }

  .empty {
    padding: 24px 12px;
    text-align: center;
  }
</style>
