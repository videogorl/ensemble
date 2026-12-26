<script lang="ts">
  import type { InsightChart, InsightNoun } from '../../lib/contract'
  import { counted, percent } from './format'

  interface Props {
    chart: InsightChart
    compact?: boolean
    selected?: string
    onselect?: (label: string) => void
  }

  let { chart, compact = false, selected, onselect }: Props = $props()

  const amount = (value: number, noun: InsightNoun) =>
    value > 0 && value < 1 ? `<1 ${noun}` : counted(Math.round(value), noun)
  const date = (at: number, options: Intl.DateTimeFormatOptions = { month: 'short', day: 'numeric' }) =>
    new Intl.DateTimeFormat(undefined, options).format(new Date(at * 1000))
  const barDate = (at: number, unit: 'day' | 'week' | 'month' | 'year') =>
    date(at, unit === 'year' ? { year: 'numeric' } : unit === 'month' ? { month: 'short', year: 'numeric' } : undefined)
  const weekday = (day: number) => new Intl.DateTimeFormat(undefined, { weekday: 'narrow' }).format(new Date(2023, 0, 1 + day))
  const hour = (value: number) => new Intl.DateTimeFormat(undefined, { hour: 'numeric' }).format(new Date(2001, 0, 1, value))
  const shares = $derived.by(() => {
    if (chart.type !== 'shares') return []
    if (!compact) return chart.shares
    const largest = new Set([...chart.shares].sort((a, b) => b.fraction - a.fraction).slice(0, 5))
    const kept = chart.shares.filter(share => largest.has(share))
    const visible = kept.filter(share => Math.round(share.fraction * 100) > 0)
    return visible.length ? visible : kept
  })
</script>

{#snippet row(label: string, fraction: number)}
  <span class="share"><span class="truncate">{label}</span><span class="dim">{percent(fraction)}</span></span>
  <span class="track"><span style:width={`${Math.min(Math.max(fraction, 0), 1) * 100}%`}></span></span>
{/snippet}

{#if chart.type === 'shares'}
  <ul role="list">
    {#each shares as share, index (index)}
      <li>
        {#if onselect}
          <button aria-pressed={selected === share.label} onclick={() => onselect(share.label)}>
            {@render row(share.label, share.fraction)}
          </button>
        {:else}
          {@render row(share.label, share.fraction)}
        {/if}
      </li>
    {/each}
  </ul>
{:else if chart.type === 'bars'}
  {const max = $derived(Math.max(1, ...chart.points.map(point => point.value)))}
  {const averaged = $derived(chart.points.findLastIndex(point => !point.partial) + 1)}
  <div class={['bars', { compact, trend: chart.split !== undefined }]} aria-hidden="true">
    {#each chart.points as point (point.at)}
      <span class={{ partial: point.partial }} style:height={`${100 * point.value / max}%`}
        title={`${barDate(point.at, chart.unit)} · ${amount(point.value, chart.noun)}${point.partial ? ' so far' : ''}`}></span>
    {/each}
    {#if chart.split !== undefined}
      <i class="earlier" style:width={`${100 * chart.split / chart.points.length}%`}
        style:bottom={`${100 * (chart.earlier ?? 0) / max}%`}></i>
      <i class="recent" style:left={`${100 * chart.split / chart.points.length}%`}
        style:width={`${100 * (averaged - chart.split) / chart.points.length}%`}
        style:bottom={`${100 * (chart.recent ?? 0) / max}%`}></i>
    {/if}
  </div>
  <div class="axis dim" aria-hidden="true">
    {#if chart.points.length}
      <span>{barDate(chart.points[0].at, chart.unit)}</span>
      <span>{barDate(chart.points[chart.points.length - 1].at, chart.unit)}</span>
    {/if}
  </div>
  {#if chart.split !== undefined}
    <div class="legend dim" aria-hidden="true"><span class="earlier">Earlier average</span><span class="recent">Recent average</span></div>
  {/if}
  {#if !compact}
    <details>
      <summary>View chart data</summary>
      <table aria-label={`${chart.noun === 'play' ? 'Plays' : 'Minutes'} by date`}>
        <thead><tr><th scope="col">Date</th><th scope="col">{chart.noun === 'play' ? 'Plays' : 'Minutes'}</th></tr></thead>
        <tbody>
          {#each chart.points as point (point.at)}
            <tr><th scope="row">{barDate(point.at, chart.unit)}</th><td>{amount(point.value, chart.noun)}{point.partial ? ' so far' : ''}</td></tr>
          {/each}
        </tbody>
      </table>
    </details>
  {/if}
{:else if chart.type === 'clock'}
  {const peak = $derived(Math.max(1, ...chart.values))}
  <div class="clock" aria-hidden="true">
    {#each { length: 7 } as _, row}
      {const day = $derived((chart.firstWeekday + row) % 7)}
      <span class="dim">{weekday(day)}</span>
      {#each { length: 24 } as _, column}
        {const value = $derived(chart.values[day * 24 + column])}
        <i style:opacity={0.08 + 0.92 * value / peak} title={`${weekday(day)} ${hour(column)} · ${amount(value, chart.noun)}`}></i>
      {/each}
    {/each}
    <span></span>
    {#each [0, 6, 12, 18] as value}<span class="hour dim">{hour(value)}</span>{/each}
  </div>
{:else}
  {const first = $derived(chart.points[0]?.at ?? 0)}
  {const span = $derived(Math.max(1, (chart.points.at(-1)?.at ?? 0) - first))}
  {const max = $derived(Math.max(1, chart.points.at(-1)?.value ?? 0))}
  {const x = (at: number) => 100 * (at - first) / span}
  <div class={['cumulative', { compact }]} aria-hidden="true">
    <svg viewBox="0 0 100 100" preserveAspectRatio="none">
      <polyline points={chart.points.map((point, index) =>
        `${index ? `${x(point.at)},${100 - 100 * chart.points[index - 1].value / max} ` : ''}${x(point.at)},${100 - 100 * point.value / max}`).join(' ')} />
    </svg>
    {#each chart.points.filter(point => chart.marks.includes(point.at)) as point (point.at)}
      <i style:left={`${x(point.at)}%`} style:bottom={`${100 * point.value / max}%`}
        title={`${date(point.at)} · ${amount(point.value, 'minute')}`}></i>
    {/each}
  </div>
  <div class="axis dim" aria-hidden="true">
    {#if chart.points.length}<span>{date(first)}</span><span>{date(chart.points[chart.points.length - 1].at)}</span>{/if}
  </div>
{/if}

<style>
  ul { display: grid; gap: 10px; padding: 0; list-style: none; }
  li, button { display: grid; gap: 4px; min-width: 0; }
  button { width: 100%; padding: 4px 8px; border-radius: 8px; min-height: var(--control); }
  button[aria-pressed='true'] { background: color-mix(in srgb, var(--accent) 14%, transparent); font-weight: 600; }
  .share { display: flex; justify-content: space-between; gap: 8px; min-width: 0; font-variant-numeric: tabular-nums; }
  .track { height: 8px; border-radius: 4px; background: color-mix(in srgb, var(--accent) 16%, transparent); overflow: hidden; }
  .track span { display: block; height: 100%; min-width: 6px; border-radius: 4px; background: var(--accent); }
  .bars { position: relative; height: 200px; display: flex; align-items: end; gap: clamp(1px, 0.5vw, 6px); border-bottom: 1px solid var(--line); }
  .bars.compact { height: 84px; }
  .bars > span { flex: 1 1 0; min-height: 1px; background: var(--accent); border-radius: 3px 3px 0 0; }
  .bars.trend > span { opacity: 0.45; }
  .bars > span.partial { opacity: 0.3; }
  .bars > i { position: absolute; left: 0; border-top: 2px solid var(--accent-text); }
  .bars > i.earlier { border-top: 2px dashed var(--dim); }
  .axis { display: flex; justify-content: space-between; font-size: var(--text-caption); }
  .legend { display: flex; gap: 16px; font-size: var(--text-caption); }
  .legend span::before { content: ''; display: inline-block; width: 18px; margin-inline-end: 4px; vertical-align: middle; border-top: 2px solid var(--accent-text); }
  .legend .earlier::before { border-top: 2px dashed var(--dim); }
  .clock { display: grid; grid-template-columns: 1.2em repeat(24, minmax(0, 1fr)); gap: 2px; font-size: var(--text-caption); align-items: center; }
  .clock i { aspect-ratio: 1; max-height: 22px; width: 100%; border-radius: 3px; background: var(--accent); }
  .clock .hour { grid-column: span 6; white-space: nowrap; }
  .cumulative { position: relative; height: 180px; border-bottom: 1px solid var(--line); margin: 6px 6px 0; }
  .cumulative.compact { height: 72px; }
  svg { width: 100%; height: 100%; overflow: visible; }
  polyline { fill: none; stroke: var(--accent); stroke-width: 2; vector-effect: non-scaling-stroke; }
  .cumulative i { position: absolute; width: 9px; height: 9px; border-radius: 50%; background: var(--accent); translate: -50% 50%; }
  details { margin-block-start: 6px; }
  summary { padding-block: 11px; margin-block: -11px; cursor: pointer; width: fit-content; }
  table { border-collapse: collapse; margin-block: 8px; }
  th, td { padding: 4px 16px 4px 0; text-align: start; }
</style>
