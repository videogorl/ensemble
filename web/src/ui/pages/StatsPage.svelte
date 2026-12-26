<script lang="ts">
  import ChartColumn from 'lucide-svelte/icons/chart-column'
  import ChevronLeft from 'lucide-svelte/icons/chevron-left'
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import type { StatsKind, StatsPeriod, StatsRange } from '../../lib/contract'
  import { sourceAccount } from '../../lib/library/source'
  import { statsRanges } from '../../lib/library/stats'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Skeleton from '../components/Skeleton.svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import { Resource } from '../state/resource.svelte'
  import StatsChart from '../stats/StatsChart.svelte'
  import StatsRankings from '../stats/StatsRankings.svelte'
  import { counted, minutes, rankingTitles, statsLabel } from '../stats/format'

  const app = useApp()
  const kinds = ['artists', 'songs', 'albums'] as const
  const previous = $derived(Number(app.router.query.get('offset')))
  const offset = $derived(Number.isInteger(previous) ? Math.max(-120, Math.min(0, previous)) : 0)
  const selectedRange = $derived(app.router.query.get('range') as StatsRange | null)
  const range = $derived(selectedRange && Object.hasOwn(statsRanges, selectedRange) ? selectedRange : 'week')
  const period: StatsPeriod = $derived({ range, offset: range === 'allTime' ? 0 : offset })
  const kind = $derived(kinds.find(value => value === app.router.query.get('ranking')))
  const cloudReady = $derived(app.cloud.phase === 'signedIn' || app.cloud.phase === 'paused')
  const cloudOnly = $derived(app.library.phase === 'signedOut' && cloudReady)
  const sources = $derived(app.library.sources.filter(source => source.enabled && source.key.split(':').length === 4))
  const keys = $derived(sources.map(({ key }) => key).join('|'))
  const selectedSource = $derived(app.router.query.get('source'))
  const mode = $derived(cloudOnly || (selectedSource === 'icloud' && cloudReady) ? 'icloud'
    : sources.find(({ key }) => key === selectedSource)?.key ?? '')
  let metric = $state<'time' | 'plays'>('time')
  const loadedSources = $derived(app.library.phase === 'ready' && app.library.progress === undefined)
  const liveRevision = $derived(app.library.historyRevision)
  const scope = $derived(`${mode}|${mode === 'icloud' ? '' : keys}|${cloudReady}`)
  const requestKey = $derived(`${scope}|${period.range}|${period.offset}|${liveRevision ?? 0}`)
  const stats = new Resource(async () => {
    const key = requestKey
    if (!loadedSources && mode !== 'icloud') return { key }
    const selected = mode
    const requested = period
    if (selected === 'icloud') return { key, value: await app.services.cloud.listeningStats(requested) }
    const cleared = cloudReady ? await app.services.cloud.listeningClearedAt() : undefined
    const [value] = await app.services.library.plexStats([requested], selected || undefined, cleared)
    return { key, value }
  })
  const snapshot = $derived(stats.value?.key === requestKey ? stats.value?.value : undefined)
  const time = $derived(snapshot?.byTime !== undefined && (!kind || metric === 'time'))
  const overview = $derived(statsLink())
  const isPending = $derived(!snapshot && !stats.failed)

  function statsLink(ranking?: StatsKind) {
    const query = new URLSearchParams()
    if (range !== 'week') query.set('range', range)
    if (period.offset) query.set('offset', String(period.offset))
    if (mode) query.set('source', mode)
    if (ranking) query.set('ranking', ranking)
    return paths.stats + (query.size ? `?${query}` : '')
  }

  $effect(() => {
    if (stats.loaded || stats.failed) void app.router.contentReady()
  })
</script>

<PageHeader title={kind ? rankingTitles[kind] : 'Stats'} backTo={kind ? overview : undefined} />
<div class="controls">
  <label>Period
    <select value={range} onchange={event => app.router.setQuery({ range: event.currentTarget.value, offset: undefined })}>
      {#each Object.entries(statsRanges) as [value, label]}<option {value}>{label}</option>{/each}
    </select>
  </label>
  <label>History
    <select value={mode} onchange={event => app.router.setQuery({ source: event.currentTarget.value })}>
      {#if !cloudOnly}<option value="">All Plex libraries</option>{/if}
      {#each sources as source (source.key)}
        {const account = $derived(app.library.accounts.find(row => row.id === sourceAccount(source.key)))}
        <option value={source.key}>{source.library} · {source.server}{app.library.accounts.length > 1 && account ? ` · ${account.name}` : ''}</option>
      {/each}
      {#if cloudReady}<option value="icloud">Ensemble recordings in iCloud</option>{/if}
    </select>
  </label>
  {#if kind && mode === 'icloud'}
    <label>Rank by
      <select bind:value={metric}><option value="time">Minutes</option><option value="plays">Plays</option></select>
    </label>
  {/if}
</div>

<div class="period">
  {#if range !== 'allTime'}
    <button class="icon-button" aria-label="Previous period" disabled={offset <= -120}
      onclick={() => app.router.setQuery({ offset: String(offset - 1) })}><ChevronLeft size={20} /></button>
  {/if}
  <span aria-live="polite">{statsLabel(period)}</span>
  {#if range !== 'allTime'}
    <button class="icon-button" aria-label="Next period" disabled={offset === 0}
      onclick={() => app.router.setQuery({ offset: offset === -1 ? undefined : String(offset + 1) })}><ChevronRight size={20} /></button>
  {/if}
</div>

<div class="results" aria-busy={isPending}>
  {#if stats.failed || (snapshot && !snapshot.available && snapshot.incomplete)}
    <Message icon={ChartColumn} title="Listening history couldn’t load" detail="Check your connection and access to the selected history.">
      <button class="pill" onclick={stats.retry}>Try Again</button>
    </Message>
  {:else if !snapshot}
    <Skeleton shape="rows" />
  {:else}
    {#if snapshot.incomplete}<p role="status" class="dim">Some history was unavailable. These totals cover the history that loaded.</p>{/if}
    {#if !snapshot.plays && !snapshot.seconds}
      <Message icon={ChartColumn} title="No listening in this period"
        detail={mode === 'icloud' ? 'Recordings from Ensemble devices appear here after they sync.' : 'Completed plays reported by Plex appear here.'} />
    {:else}
      {const rankings = $derived(time && snapshot.byTime ? snapshot.byTime : snapshot.rankings)}
      {#if kind}
        <StatsRankings {kind} rows={rankings[kind]} {time} />
      {:else}
        <section class="hero">
          <div class="summary">
            <span>{mode === 'icloud' ? 'Ensemble recordings in iCloud' : 'Plex play history'}</span>
            <strong>{snapshot.seconds === undefined ? counted(snapshot.plays, 'play') : minutes(snapshot.seconds)}</strong>
            <span class="dim">{counted(snapshot.songCount, 'song')} · {counted(snapshot.artistCount, 'artist')}</span>
            <span class="dim">{mode === 'icloud'
              ? 'Time recorded and synced by your Ensemble devices.'
              : 'Plex reports completed plays without listening time.'}</span>
          </div>
          <StatsChart {snapshot} />
        </section>
        {#each kinds as type}
          {#if rankings[type].length}<StatsRankings kind={type} rows={rankings[type]} {time} seeAll={statsLink(type)} />{/if}
        {/each}
      {/if}
    {/if}
  {/if}
</div>

<style>
  .controls { display: flex; flex-wrap: wrap; gap: 8px 16px; padding-block: 8px; }
  label { display: grid; gap: 3px; font-size: var(--text-caption); min-width: 0; max-width: 100%; }
  select { min-width: 0; max-width: 100%; min-height: 40px; padding-inline: 10px; color: var(--ink); background: var(--fill); border: 1px solid var(--line); border-radius: 8px; }
  .period { display: flex; align-items: center; gap: 8px; min-height: 44px; font-weight: 600; }
  .period span { min-width: 11rem; text-align: center; }
  .period button:disabled { opacity: 0.35; }
  .hero { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.5fr); gap: 22px; background: var(--fill); border: 1px solid var(--line); border-radius: 18px; padding: clamp(16px, 3vw, 32px); }
  .summary { display: grid; align-content: center; gap: 8px; }
  strong { color: var(--accent-text); font-size: clamp(2rem, 4.5vw, 3.5rem); line-height: 1.04; letter-spacing: -0.04em; }
  .results { min-height: 360px; }
  @media (max-width: 700px) { .hero { grid-template-columns: 1fr; } }
</style>
