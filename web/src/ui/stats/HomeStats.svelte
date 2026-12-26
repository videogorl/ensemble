<script lang="ts">
  import ArrowDownRight from 'lucide-svelte/icons/arrow-down-right'
  import ArrowUpRight from 'lucide-svelte/icons/arrow-up-right'
  import ChartColumn from 'lucide-svelte/icons/chart-column'
  import { plexStatsWithCutoff } from '../../lib/library/stats'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import { Resource } from '../state/resource.svelte'
  import { comparisonText, counted, feedLabels, feedRanges } from './format'

  const app = useApp()
  const sources = $derived(app.library.sources.filter(source => source.enabled && source.key.split(':').length === 4)
    .map(source => source.key).join('|'))
  const ready = $derived(app.library.phase === 'ready' && app.library.progress === undefined)
  const cloudReady = $derived(app.cloud.phase === 'signedIn' || app.cloud.phase === 'paused')
  const history = $derived(app.library.historyRevision)
  const requestKey = $derived(`${sources}|${cloudReady}|${app.cloud.scope ?? ''}|${history ?? 0}`)
  const cards = new Resource(async () => {
    const key = requestKey
    if (!ready || !sources) return { key, cards: [] }
    const results = await plexStatsWithCutoff(app.services.cloud, app.services.library, feedRanges.map(range => ({ range, offset: 0 })))
    return { key, cards: results.filter(result => result.plays > 0) }
  })
  const shown = $derived(cards.value?.key === requestKey ? cards.value?.cards ?? [] : [])
</script>

<section aria-labelledby="your-stats">
  <header><h2 id="your-stats">Your Stats</h2><a href={paths.stats}>View Stats</a></header>
  <div class="cards">
    {#each feedRanges as range (range)}
      {const card = $derived(shown.find(result => result.period.range === range))}
      <a class="summary" href={`${paths.stats}?range=${range}`}>
        <ChartColumn size={20} aria-hidden="true" />
        <span>{feedLabels[range as keyof typeof feedLabels]}</span>
        <strong>{card ? counted(card.plays, 'Plex play') : 'Plex history'}</strong>
        {#if card?.rankings.artists[0]}<span class="truncate">Top artist: {card.rankings.artists[0].title}</span>{/if}
        {const comparison = $derived(card && comparisonText(card))}
        {#if comparison}
          <span class="dim">
            {#if card!.comparison!.change > 0}<ArrowUpRight size={14} aria-hidden="true" />{:else}<ArrowDownRight size={14} aria-hidden="true" />{/if}
            {comparison}
          </span>
        {/if}
        {#if card}
          {const max = $derived(Math.max(1, ...card.buckets.map(bucket => bucket.value)))}
          <span class="bars" aria-hidden="true">
            {#each card.buckets as bucket (bucket.at)}<i style:height={`${100 * bucket.value / max}%`}></i>{/each}
          </span>
        {/if}
        {#if card?.incomplete}<span class="dim">Partial history</span>{/if}
      </a>
    {/each}
  </div>
</section>

<style>
  section { padding-block: 10px 18px; }
  header { display: flex; justify-content: space-between; gap: 10px; align-items: baseline; min-block-size: 42px; }
  header a { padding-block: 11px; margin-block: -11px; color: var(--accent-text); font-weight: 600; }
  h2 { font-size: var(--text-section); }
  .cards { display: grid; grid-template-columns: repeat(3, minmax(130px, 1fr)); overflow: auto; gap: 12px; padding: 4px; margin-inline: -4px; }
  .summary { display: grid; grid-template-columns: minmax(0, 1fr); align-content: start; gap: 7px; min-height: 124px; padding: 14px; border-radius: 14px; background: var(--fill); border: 1px solid var(--line); }
  .summary > :global(svg), strong { color: var(--accent-text); }
  .dim :global(svg) { display: inline; vertical-align: -2px; }
  .bars { display: flex; align-items: end; gap: 2px; height: 36px; }
  .bars i { flex: 1; min-height: 1px; border-radius: 2px 2px 0 0; background: var(--accent); }
</style>
