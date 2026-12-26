<script lang="ts">
  import ArrowDown from 'lucide-svelte/icons/arrow-down'
  import ArrowUp from 'lucide-svelte/icons/arrow-up'
  import Play from 'lucide-svelte/icons/play'
  import Sparkle from 'lucide-svelte/icons/sparkle'
  import type { StatsEntry, StatsKind, StatsMovement, StatsPeriod } from '../../lib/contract'
  import Artwork from '../components/Artwork.svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import { counted, minutes, movementLabel, movementText, rankingTitles } from './format'

  interface Props {
    kind: StatsKind
    rows: StatsEntry[]
    time: boolean
    period: StatsPeriod
    movement?: Record<string, StatsMovement>
    footnote?: boolean
    seeAll?: string
  }

  let { kind, rows, time, period, movement, footnote = false, seeAll }: Props = $props()
  const app = useApp()
  const playable = $derived(rows.flatMap(({ item }) =>
    item?.kind === 'track' && !item.row.unplayableReason ? [item.row] : []))
  const title = $props.id()
  const shown = $derived(seeAll ? rows.slice(0, kind === 'songs' ? 4 : 10) : rows)
  const marksNew = $derived(rows.some(row => movement?.[row.id] === 'new'))

  function play(id: string) {
    const position = playable.findIndex(track => track.id === id)
    if (position >= 0) app.play(playable, position)
  }
</script>

<section aria-labelledby={title}>
  <header>
    <h2 id={title}>{rankingTitles[kind]}</h2>
    {#if seeAll}<a href={seeAll} aria-label={`See All ${rankingTitles[kind]}`}>See All</a>{/if}
  </header>
  <ol role="list" class={{ cards: !!seeAll && kind !== 'songs' }}>
    {#each shown as entry, index (entry.id)}
      {const item = $derived(entry.item)}
      {const href = $derived(item?.kind === 'album' ? paths.album(item.row.id) : item?.kind === 'artist' ? paths.artist(item.row.id) : undefined)}
      <li>
        {const moved = $derived(movement?.[entry.id])}
        {const marker = $derived(moved === undefined ? '' : movementText(moved, index + 1, period))}
        <span class="rank" title={marker || undefined}>
          <span class="visually-hidden">Rank</span>{index + 1}
          {#if moved === 'new'}<Sparkle size={11} aria-hidden="true" />
          {:else if moved !== undefined && moved > index + 1}<ArrowUp size={11} aria-hidden="true" />
          {:else if moved !== undefined}<ArrowDown size={11} aria-hidden="true" />{/if}
          {#if marker}<span class="visually-hidden">{marker}</span>{/if}
        </span>
        {#snippet label()}
          <Artwork artwork={item?.row.artwork} size={seeAll && kind !== 'songs' ? 160 : 44} round={kind === 'artists'} />
          <span class="description">
            <span class="truncate title">{entry.title}</span>
            {#if entry.subtitle}<span class="dim truncate">{entry.subtitle}</span>{/if}
          </span>
        {/snippet}
        {#if href}
          <a class="entry" {href}>{@render label()}</a>
        {:else if item?.kind === 'track' && !item.row.unplayableReason}
          <button class="entry" onclick={() => play(item.row.id)} aria-label={`Play ${entry.title}${entry.subtitle ? ` by ${entry.subtitle}` : ''}`}>
            {@render label()}<Play size={16} />
          </button>
        {:else}
          <div class="entry">{@render label()}</div>
        {/if}
        <span class="metric dim">{time ? minutes(entry.seconds ?? 0) : counted(entry.plays, kind === 'songs' ? 'play' : 'song play')}</span>
      </li>
    {/each}
  </ol>
  {#if footnote && movement}
    <p class="footnote dim">↑↓ compared with {movementLabel(period)}{marksNew ? ' · ✦ new' : ''}</p>
  {/if}
</section>

<style>
  section { padding-block: 14px; }
  header { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; margin-block-end: 8px; }
  header a { padding-block: 11px; margin-block: -11px; font-weight: 600; color: var(--accent-text); }
  h2 { font-size: var(--text-section); }
  ol { padding: 0; margin: 0; list-style: none; }
  li { display: grid; grid-template-columns: 2rem minmax(0, 1fr) auto; gap: 8px; align-items: center; min-height: 54px; }
  .rank { display: flex; flex-direction: column; align-items: center; font-weight: 700; font-variant-numeric: tabular-nums; }
  .rank :global(svg) { color: var(--dim); }
  .footnote { font-size: var(--text-caption); padding-block-start: 8px; }
  .entry { display: grid; grid-template-columns: 44px minmax(0, 1fr) auto; align-items: center; gap: 10px; min-width: 0; text-align: start; }
  button.entry { width: 100%; }
  .description { display: grid; min-width: 0; }
  .description .dim, .metric { font-size: var(--text-caption); }
  .title { font-weight: 600; }
  .metric { white-space: nowrap; }
  .cards {
    display: grid;
    grid-auto-flow: column;
    grid-auto-columns: clamp(126px, 14vw, 170px);
    gap: 14px;
    overflow-x: auto;
    padding: 4px;
    margin-inline: -4px;
  }
  .cards li { display: flex; flex-direction: column; align-items: stretch; position: relative; gap: 3px; min-width: 0; }
  .cards .entry { display: grid; grid-template-columns: minmax(0, 1fr); }
  .cards .rank {
    position: absolute;
    z-index: 1;
    inset: 4px auto auto 4px;
    min-width: 28px;
    padding: 3px 7px;
    border-radius: 999px;
    background: var(--fill);
    pointer-events: none;
  }
</style>
