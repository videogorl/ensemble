<script lang="ts">
  import type { InsightCard } from '../../lib/contract'
  import { shiftDays } from '../../lib/library/stats'
  import { counted } from './format'

  let { calendar, noun }: { calendar: NonNullable<InsightCard['calendar']>; noun: 'minute' | 'play' } = $props()
  const minutes = $derived(new Map(calendar.days))
  const peak = $derived(Math.max(1, ...minutes.values()))
  const date = (at: number) => new Date(at * 1000)
  const weekday = (day: number) => new Intl.DateTimeFormat(undefined, { weekday: 'narrow' }).format(new Date(2023, 0, 1 + day))
  const dayName = (at: number) => new Intl.DateTimeFormat(undefined, { weekday: 'long', month: 'long', day: 'numeric' }).format(date(at))
  const weeks = $derived.by(() => {
    let week = shiftDays(calendar.start, -((date(calendar.start).getDay() - calendar.firstWeekday + 7) % 7))
    const list: { at: number; days: number[]; month: string }[] = []
    let labelled = -3
    for (; week < calendar.end; week = shiftDays(week, 7)) {
      const days = Array.from({ length: 7 }, (_, offset) => shiftDays(week, offset))
      const first = list.length ? days.find(day => date(day).getDate() === 1) : week
      const named = first !== undefined && list.length - labelled >= 3
      if (named) labelled = list.length
      list.push({ at: week, days, month: named ? new Intl.DateTimeFormat(undefined, { month: 'short' }).format(date(first)) : '' })
    }
    return list
  })
  const streak = $derived(calendar.current > 0
    ? `Current streak ${counted(calendar.current, 'day')} · longest ${counted(calendar.longest, 'day')}`
    : `Longest streak ${counted(calendar.longest, 'day')} · no current streak`)
  const scrollToEnd = (node: HTMLElement) => { node.scrollLeft = node.scrollWidth }
</script>

<section aria-label={`Listening calendar. ${streak}. Listened on ${counted(minutes.size, 'day')}.`}>
  <h3>{streak}</h3>
  <div class="grid" aria-hidden="true">
    <div class="week dim">
      <span></span>
      {#each { length: 7 } as _, offset}<span>{weekday((calendar.firstWeekday + offset) % 7)}</span>{/each}
    </div>
    <div class="weeks" {@attach scrollToEnd}>
      {#each weeks as week (week.at)}
        <div class="week">
          <span class="month dim">{week.month}</span>
          {#each week.days as day (day)}
            {const value = $derived(minutes.get(day) ?? 0)}
            <span class={{ cell: day >= calendar.start && day < calendar.end, listened: value > 0 }}
              style:--depth={`${20 + 80 * Math.min(value / peak, 1)}%`}
              title={day >= calendar.start && day < calendar.end
                ? `${dayName(day)} · ${value ? counted(Math.max(1, Math.round(value)), noun) : 'no listening'}` : undefined}></span>
          {/each}
        </div>
      {/each}
    </div>
  </div>
  {#if calendar.note}<p class="dim">{calendar.note}</p>{/if}
</section>

<style>
  section { display: grid; grid-template-columns: minmax(0, 1fr); gap: 10px; min-width: 0; }
  h3 { font-size: var(--text-large); }
  .grid { display: flex; gap: 3px; min-width: 0; font-size: var(--text-caption); }
  .weeks { display: flex; gap: 3px; overflow-x: auto; min-width: 0; padding-inline-end: 28px; }
  .week { display: grid; grid-template-rows: repeat(8, 14px); gap: 3px; flex: none; width: 14px; line-height: 14px; }
  .month { white-space: nowrap; }
  .cell { border-radius: 3px; background: var(--fill-strong); }
  .cell.listened { background: color-mix(in srgb, var(--accent) var(--depth), transparent); }
</style>
