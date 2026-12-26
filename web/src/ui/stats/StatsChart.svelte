<script lang="ts">
  import type { StatsSnapshot } from '../../lib/contract'
  import { statsInterval } from '../../lib/library/stats'
  import { counted, minutes } from './format'

  let { snapshot }: { snapshot: StatsSnapshot } = $props()
  const time = $derived(snapshot.seconds !== undefined)
  const max = $derived(Math.max(1, ...snapshot.buckets.map(({ value }) => value)))
  const date = (at: number) => new Date(at * 1000)
  const filling = $derived.by(() => {
    const [start, end] = statsInterval(snapshot.period)
    const now = Date.now() / 1000
    return start <= now && now < end ? snapshot.buckets.findLast(bucket => bucket.at <= now)?.at : undefined
  })
  const chartDate = $derived(new Intl.DateTimeFormat(undefined,
    snapshot.period.range === 'allTime' ? { year: 'numeric' }
      : snapshot.period.range === 'year' ? { month: 'short' } : { month: 'short', day: 'numeric' }))
</script>

<figure>
  <figcaption>{time ? 'Listening time' : 'Completed Plex plays'} by {({ week: 'day', month: 'day', sixMonths: 'week', year: 'month', allTime: 'year' })[snapshot.period.range]}</figcaption>
  <div class="bars" aria-hidden="true">
    {#each snapshot.buckets as { at, value } (at)}
      <span class={{ filling: at === filling }} style:--height={`${100 * value / max}%`}
        title={`${chartDate.format(date(at))} · ${time ? minutes(value) : counted(value, 'play')}${at === filling ? ' so far' : ''}`}></span>
    {/each}
  </div>
  <div class="axis dim" aria-hidden="true">
    {#if snapshot.buckets.length}
      <span>{chartDate.format(date(snapshot.buckets[0].at))}</span>
      <span>{chartDate.format(date(snapshot.buckets[snapshot.buckets.length - 1].at))}</span>
    {/if}
  </div>
  <details>
    <summary>View chart data</summary>
    <table aria-label={time ? 'Listening time by date' : 'Completed Plex plays by date'}>
      <thead><tr><th scope="col">Date</th><th scope="col">{time ? 'Listening time' : 'Plays'}</th></tr></thead>
      <tbody>
        {#each snapshot.buckets as { at, value } (at)}
          <tr><th scope="row">{chartDate.format(date(at))}</th><td>{time ? minutes(value) : value}{at === filling ? ' so far' : ''}</td></tr>
        {/each}
      </tbody>
    </table>
  </details>
</figure>

<style>
  figure { margin: 0; min-width: 0; }
  figcaption { font-weight: 600; margin-block-end: 12px; }
  .bars { height: 134px; display: flex; align-items: end; gap: clamp(2px, 0.7vw, 8px); border-bottom: 1px solid var(--line); }
  .bars span { flex: 1 1 0; height: var(--height); min-height: 1px; background: var(--accent); border-radius: 4px 4px 0 0; }
  .bars span.filling { opacity: 0.4; }
  .axis { display: flex; justify-content: space-between; min-height: 24px; font-size: var(--text-caption); }
  details { margin-block-start: 6px; }
  summary { padding-block: 11px; margin-block: -11px; cursor: pointer; width: fit-content; }
  table { border-collapse: collapse; margin-block: 8px; }
  th, td { padding: 4px 16px 4px 0; text-align: start; }
</style>
