<script lang="ts">
  import ArrowUpDown from 'lucide-svelte/icons/arrow-up-down'
  import { useApp } from '../state/app.svelte'
  import type { ListView } from '../state/listView.svelte'

  let { view, grouping, indexable = false }: { view: ListView; indexable?: boolean; grouping?: { id: string; label: string }[] } = $props()
  const app = useApp()

  function open(event: MouseEvent) {
    app.overlays.openMenu(event, 'Sort by', [
      view.options.map(({ id, label }) => ({
        label,
        checked: id === view.sort.id,
        run: () => view.choose({ sort: id === view.options[0].id ? undefined : id, reverse: undefined }),
      })),
      [
        {
          label: 'Reverse Order',
          checked: view.reversed,
          run: () => view.choose({ reverse: view.reversed ? undefined : '1' }),
        },
      ],
      ...(indexable ? [[{
        label: 'Show A–Z Index', checked: view.indexed,
        run: () => { view.showIndex = !view.indexed },
      }]] : []),
      ...(grouping ? [grouping.map(({ id, label }) => ({
        label: `Group by ${label}`,
        checked: id === (view.group ?? grouping[0].id),
        run: () => view.choose({ group: id }),
      }))] : []),
    ])
  }
</script>

<button class="icon-button" aria-label="Sort by {view.sort.label}" title="Sort" aria-haspopup="menu" onclick={open}>
  <ArrowUpDown size={18} />
</button>
