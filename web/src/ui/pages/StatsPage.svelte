<script lang="ts">
  import ArrowDownRight from 'lucide-svelte/icons/arrow-down-right'
  import ArrowUpRight from 'lucide-svelte/icons/arrow-up-right'
  import ChartColumn from 'lucide-svelte/icons/chart-column'
  import ChevronLeft from 'lucide-svelte/icons/chevron-left'
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import CircleQuestionMark from 'lucide-svelte/icons/circle-question-mark'
  import ListPlus from 'lucide-svelte/icons/list-plus'
  import Play from 'lucide-svelte/icons/play'
  import Radio from 'lucide-svelte/icons/radio'
  import Shuffle from 'lucide-svelte/icons/shuffle'
  import type { InsightKind, StatsKind, StatsPeriod, StatsRange } from '../../lib/contract'
  import { sourceAccount } from '../../lib/library/source'
  import { plexInsightsWithCutoff, plexStatsWithCutoff, statsKinds, statsRanges } from '../../lib/library/stats'
  import { insightLabels } from '../../lib/library/statsInsights'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Skeleton from '../components/Skeleton.svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import { Resource } from '../state/resource.svelte'
  import InsightCard from '../stats/InsightCard.svelte'
  import InsightDetail from '../stats/InsightDetail.svelte'
  import InsightLayoutDialog from '../stats/InsightLayoutDialog.svelte'
  import { arrangedCards, readInsightLayout, saveInsightLayout, type InsightLayout } from '../stats/insightLayout'
  import StatsAbout from '../stats/StatsAbout.svelte'
  import StatsChart from '../stats/StatsChart.svelte'
  import StatsRankings from '../stats/StatsRankings.svelte'
  import {
    comparisonText, counted, currentTitles, minutes, number, periodPhrase, rankingTitles, statsLabel,
  } from '../stats/format'

  const app = useApp()
  const previous = $derived(Number(app.router.query.get('offset')))
  const offset = $derived(Number.isInteger(previous) ? Math.max(-120, Math.min(0, previous)) : 0)
  const selectedRange = $derived(app.router.query.get('range') as StatsRange | null)
  const range = $derived(selectedRange && Object.hasOwn(statsRanges, selectedRange) ? selectedRange : 'week')
  const period: StatsPeriod = $derived({ range, offset: range === 'allTime' ? 0 : offset })
  const kind = $derived(statsKinds.find(value => value === app.router.query.get('ranking')))
  const insight = $derived(Object.keys(insightLabels).find(value => value === app.router.query.get('insight')) as InsightKind | undefined)
  const allInsights = $derived(app.router.query.get('view') === 'insights')
  const cloudReady = $derived(app.cloud.phase === 'signedIn' || app.cloud.phase === 'paused')
  const cloudOnly = $derived(app.library.phase === 'signedOut' && cloudReady)
  const sources = $derived(app.library.sources.filter(source => source.enabled && source.key.split(':').length === 4))
  const keys = $derived(sources.map(({ key }) => key).join('|'))
  const selectedSource = $derived(app.router.query.get('source'))
  const mode = $derived(cloudOnly || (selectedSource === 'icloud' && cloudReady) ? 'icloud'
    : sources.find(({ key }) => key === selectedSource)?.key ?? '')
  let metric = $state<'time' | 'plays'>('time')
  let layout = $state.raw(readInsightLayout())
  let editing = $state(false)
  let explaining = $state(false)
  const loadedSources = $derived(app.library.phase === 'ready' && app.library.progress === undefined)
  const liveRevision = $derived(app.library.historyRevision)
  const scope = $derived(`${mode}|${mode === 'icloud' ? '' : keys}|${cloudReady}|${app.cloud.scope ?? ''}`)
  const requestKey = $derived(`${scope}|${period.range}|${period.offset}|${liveRevision ?? 0}`)
  const stats = new Resource(async () => {
    const key = requestKey
    if (!loadedSources && mode !== 'icloud') return { key }
    const selected = mode
    const requested = period
    if (selected === 'icloud') return { key, value: await app.services.cloud.listeningStats(requested) }
    const [value] = await plexStatsWithCutoff(app.services.cloud, app.services.library, [requested], selected || undefined)
    return { key, value }
  })
  const insights = new Resource(async () => {
    const key = requestKey
    if (kind || (!loadedSources && mode !== 'icloud')) return { key }
    const selected = mode
    const requested = period
    if (selected === 'icloud') return { key, value: await app.services.cloud.listeningInsights(requested) }
    return { key, value: await plexInsightsWithCutoff(app.services.cloud, app.services.library, requested, selected || undefined) }
  })
  const snapshot = $derived(stats.value?.key === requestKey ? stats.value?.value : undefined)
  const found = $derived(insights.value?.key === requestKey ? insights.value?.value : undefined)
  const cards = $derived(found ? arrangedCards(layout, found.cards) : [])
  const card = $derived(found?.cards.find(card => card.kind === insight))
  const teaser = $derived(cards.filter(card => card.kind !== 'listeningTime').slice(0, 2))
  const time = $derived(snapshot?.byTime !== undefined && (!kind || metric === 'time'))
  const overview = $derived(statsLink())
  const isPending = $derived(!snapshot && !stats.failed)
  const comparison = $derived(snapshot && comparisonText(snapshot))
  const missingNames = $derived((snapshot?.missing ?? []).flatMap(key => sources.find(source => source.key === key)?.library ?? []))
  const leftOut = $derived(snapshot?.shared && new Intl.ListFormat('en').format(snapshot.shared))
  const title = $derived(kind ? rankingTitles[kind] : insight ? card?.label ?? insightLabels[insight] : allInsights ? 'Insights' : 'Stats')

  function statsLink(extra: { ranking?: StatsKind; view?: 'insights'; insight?: InsightKind } = {}) {
    const query = new URLSearchParams()
    if (range !== 'week') query.set('range', range)
    if (period.offset) query.set('offset', String(period.offset))
    if (mode) query.set('source', mode)
    for (const [name, value] of Object.entries(extra)) query.set(name, value)
    return paths.stats + (query.size ? `?${query}` : '')
  }

  function arrange(next: InsightLayout) {
    layout = next
    saveInsightLayout(next)
  }

  $effect(() => {
    if (stats.loaded || stats.failed) void app.router.contentReady()
  })
</script>

<PageHeader {title} backTo={kind || allInsights ? overview : insight ? statsLink({ view: 'insights' }) : undefined}>
  {#snippet actions()}
    {#if allInsights && !insight}<button class="pill" onclick={() => editing = true}>Edit Cards</button>{/if}
    <button class="icon-button" aria-label="How Stats Are Counted" title="How Stats Are Counted"
      onclick={() => explaining = true}><CircleQuestionMark size={19} /></button>
  {/snippet}
</PageHeader>
{#if explaining}<StatsAbout onclose={() => explaining = false} />{/if}
{#if editing}<InsightLayoutDialog {layout} onchange={arrange} onclose={() => editing = false} />{/if}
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
    {#if offset}
      <button class="pill" onclick={() => app.router.setQuery({ offset: undefined })}>{currentTitles[range]}</button>
    {/if}
  {/if}
</div>

<div class="results" aria-busy={isPending}>
  {#if stats.failed || (snapshot && !snapshot.available && snapshot.incomplete)}
    <Message icon={ChartColumn} title="Listening history couldn’t load" detail="Check your connection and access to the selected history.">
      <button class="pill" onclick={stats.retry}>Try Again</button>
    </Message>
  {:else if !snapshot}
    <Skeleton shape="rows" />
  {:else if snapshot.shared && !snapshot.available}
    <Message icon={ChartColumn} title="No Plex History to Count"
      detail="{mode ? 'This library is' : 'Every enabled library is'} shared with you. Plex keeps that history on the owner’s server." />
  {:else}
    {#if leftOut}
      {const one = $derived(snapshot.shared!.length === 1)}
      <p class="dim note">{leftOut} {one ? 'is' : 'are'} shared with you, so {one ? 'its' : 'their'} history isn’t counted.</p>
    {/if}
    {#if snapshot.incomplete}
      <p role="status" class="dim">Some history was unavailable{missingNames.length ? ` from ${missingNames.join(', ')}` : ''}. These totals cover the history that loaded, and comparisons and insights are left out.</p>
    {:else if snapshot.missing}
      <p role="status" class="dim">Some earlier history was unavailable, so comparisons are left out.</p>
    {/if}
    {#if !snapshot.plays && !snapshot.seconds}
      <Message icon={ChartColumn} title="No listening in this period"
        detail={mode === 'icloud' ? 'Recordings from Ensemble devices appear here after they sync.' : 'Completed plays reported by Plex appear here.'} />
    {:else}
      {const rankings = $derived(time && snapshot.byTime ? snapshot.byTime : snapshot.rankings)}
      {const movement = $derived(snapshot.movement?.[time ? 'time' : 'plays'])}
      {#if kind}
        {const playable = $derived(rankings.songs.flatMap(({ item }) =>
          item?.kind === 'track' && !item.row.unplayableReason ? [item.row] : []))}
        <div class="actions">
          {#if kind === 'songs'}
            <button class="pill primary" disabled={!playable.length} onclick={() => app.play(playable)}><Play size={15} fill="currentColor" />Play</button>
            <button class="pill" disabled={!playable.length} onclick={() => app.shuffle(playable)}><Shuffle size={15} />Shuffle</button>
            <button class="icon-button" disabled={!playable.length} aria-label="Radio" title="Radio"
              onclick={() => app.radioFrom(async () => playable)}><Radio size={19} /></button>
            {#if app.canCreatePlaylist}
              <button class="pill" disabled={!playable.length} onclick={() => app.overlays.playlistEditor = {
                kind: 'create', trackIDs: playable.map(track => track.id), acrossSources: true,
              }}><ListPlus size={15} />Save as Playlist</button>
            {/if}
          {/if}
          <span class="dim">{number(rankings[kind].length)} ranked</span>
        </div>
        <StatsRankings {kind} rows={rankings[kind]} {time} period={snapshot.period} {movement} footnote />
      {:else if insight}
        {#if card}
          {#key `${requestKey}|${card.kind}`}<InsightDetail {card} />{/key}
        {:else}
          {@render insightState('No Data for This Range', 'Try another range.')}
        {/if}
      {:else if allInsights}
        {#if cards.length}
          <div class="cards">
            {#each cards as card (card.kind)}<InsightCard {card} href={statsLink({ insight: card.kind })} />{/each}
          </div>
          {#if found?.thin}<p class="dim note">{found.thin}</p>{/if}
        {:else}
          {@render insightState(found?.cards.length ? 'All Cards Are Hidden' : 'No Insights for This Range',
            found?.cards.length ? 'Choose Edit Cards to bring some back.' : found?.thin ?? 'Try another range, or listen a little more.')}
        {/if}
      {:else}
        <section class="hero">
          <div class="summary">
            <span>{mode === 'icloud' ? 'You listened for' : 'Plex counted'}</span>
            <strong>{snapshot.seconds === undefined ? counted(snapshot.plays, 'play') : minutes(snapshot.seconds)}</strong>
            <span>{periodPhrase(snapshot.period)}</span>
            {#if comparison}
              <span class="comparison">
                {#if snapshot.comparison!.change > 0}<ArrowUpRight size={15} aria-hidden="true" />{:else}<ArrowDownRight size={15} aria-hidden="true" />{/if}
                {comparison}
              </span>
            {/if}
            <span class="dim">{counted(snapshot.songCount, 'different song')} · {counted(snapshot.artistCount, 'artist')}</span>
            <span class="dim">{mode === 'icloud'
              ? 'Ensemble recordings in iCloud, synced by your devices.'
              : 'From Plex play history, which has completed plays without listening time.'}</span>
          </div>
          <StatsChart {snapshot} />
        </section>
        {#each statsKinds as type}
          {#if rankings[type].length}
            <StatsRankings kind={type} rows={rankings[type]} {time} period={snapshot.period} {movement}
              footnote={type === 'artists'} seeAll={statsLink({ ranking: type })} />
          {/if}
        {/each}
        <section class="insights" aria-labelledby="insights-title">
          <header>
            <h2 id="insights-title">Insights</h2>
            {#if found?.cards.length}<a href={statsLink({ view: 'insights' })} aria-label="See All Insights">See All</a>{/if}
          </header>
          {#if teaser.length}
            <div class="cards">
              {#each teaser as card (card.kind)}<InsightCard {card} href={statsLink({ insight: card.kind })} />{/each}
            </div>
          {:else if !found?.cards.length}
            {@render insightState('No Insights for This Range', found?.thin ?? 'Try another range, or listen a little more.')}
          {/if}
        </section>
      {/if}
    {/if}
  {/if}
</div>

{#snippet insightState(title: string, detail: string)}
  {#if insights.failed}
    <Message icon={ChartColumn} title="Couldn’t Load Insights" detail="Your listening history could not be read.">
      <button class="pill" onclick={insights.retry}>Try Again</button>
    </Message>
  {:else if !found}
    <Skeleton shape="rows" />
  {:else if found.missing}
    <p class="dim note">Insights are left out because some history was unavailable.</p>
  {:else}
    <Message icon={ChartColumn} {title} {detail} />
  {/if}
{/snippet}

<style>
  .controls { display: flex; flex-wrap: wrap; gap: 8px 16px; padding-block: 8px; }
  label { display: grid; gap: 3px; font-size: var(--text-caption); min-width: 0; max-width: 100%; }
  .period { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; min-height: 44px; font-weight: 600; }
  .period span { min-width: 11rem; text-align: center; }
  .period button:disabled { opacity: 0.35; }
  .hero { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.5fr); gap: 22px; background: var(--fill); border: 1px solid var(--line); border-radius: 18px; padding: clamp(16px, 3vw, 32px); }
  .summary { display: grid; align-content: center; gap: 8px; }
  .comparison :global(svg) { display: inline; vertical-align: -2px; }
  strong { color: var(--accent-text); font-size: clamp(2rem, 4.5vw, 3.5rem); line-height: 1.04; letter-spacing: -0.04em; }
  .actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px 12px; padding-block: 8px; }
  .insights { padding-block: 14px; }
  .insights header { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; margin-block-end: 8px; }
  .insights header a { padding-block: 11px; margin-block: -11px; font-weight: 600; color: var(--accent-text); }
  h2 { font-size: var(--text-section); }
  .cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(320px, 100%), 1fr)); align-items: start; gap: 14px; }
  .note { padding-block: 12px; }
  .results { min-height: 360px; }
  @media (max-width: 700px) { .hero { grid-template-columns: 1fr; } }
</style>
