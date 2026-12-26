<script lang="ts">
  import ArrowDown from 'lucide-svelte/icons/arrow-down'
  import ArrowUp from 'lucide-svelte/icons/arrow-up'
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import PinOff from 'lucide-svelte/icons/pin-off'
  import type { ResolvedPin } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Artwork from './Artwork.svelte'

  const app = useApp()
  const pins = $derived(app.pins.value ?? [])
  let dragged = $state<string>()
  let dropTarget = $state<string>()
  let saving = $state(false)
  let status = $state('')

  async function move(from: number, to: number) {
    if (saving || app.cloud.phase !== 'signedIn' || from < 0 || to < 0 || to >= pins.length || from === to) return
    const ordered = pins.slice()
    const [pin] = ordered.splice(from, 1)
    ordered.splice(to, 0, pin)
    saving = true
    try {
      const saved = await app.attempt(
        app.services.cloud.editPins({ kind: 'reorder', ids: ordered.flatMap(row => row.pins) }),
        error => error instanceof Error ? error.message : 'Couldn’t reorder pins in iCloud. Try again.',
      )
      if (saved) status = `${pin.title}, position ${to + 1} of ${ordered.length}.`
    } finally {
      saving = false
    }
  }

  function start(event: DragEvent, pin: ResolvedPin) {
    if (app.cloud.phase !== 'signedIn' || !event.dataTransfer) return event.preventDefault()
    dragged = pin.pins[0]
    event.dataTransfer.effectAllowed = 'move'
    event.dataTransfer.setData('text/plain', pin.title)
  }

  function over(event: DragEvent, pin: ResolvedPin) {
    if (!dragged || dragged === pin.pins[0]) return
    event.preventDefault()
    dropTarget = pin.pins[0]
  }

  function end() {
    dragged = undefined
    dropTarget = undefined
  }

  function drop(event: DragEvent, to: number) {
    if (!dragged) return
    event.preventDefault()
    void move(pins.findIndex(pin => pin.pins[0] === dragged), to)
    end()
  }

  function menu(event: MouseEvent, pin: ResolvedPin, index: number) {
    if (app.cloud.phase !== 'signedIn') return
    app.overlays.openMenu(event, pin.title, [[
      ...(index > 0 ? [{ label: 'Move Up', icon: ArrowUp, run: () => void move(index, index - 1) }] : []),
      ...(index < pins.length - 1 ? [{ label: 'Move Down', icon: ArrowDown, run: () => void move(index, index + 1) }] : []),
      {
        label: 'Unpin', icon: PinOff, run: () => void app.attempt(
          app.services.cloud.editPins({ kind: 'unpin', ids: pin.pins }),
          error => error instanceof Error ? error.message : 'Couldn’t unpin in iCloud. Try again.',
        ),
      },
    ]])
  }

  function shortcut(event: KeyboardEvent, index: number) {
    if (!event.altKey || !['ArrowUp', 'ArrowDown'].includes(event.key)) return
    event.preventDefault()
    void move(index, index + (event.key === 'ArrowUp' ? -1 : 1))
  }
</script>

<ul aria-label="Pins">
  {#each pins as pin, index (pin.pins[0])}
    {const href = $derived(paths[pin.type](pin.routeID))}
    <li>
      <a
        {href}
        class={{ current: app.router.path === href, 'drop-target': dropTarget === pin.pins[0] }}
        aria-current={app.router.path === href ? 'page' : undefined}
        aria-keyshortcuts="Alt+ArrowUp Alt+ArrowDown"
        draggable="true"
        ondragstart={(event) => start(event, pin)}
        ondragover={(event) => over(event, pin)}
        ondrop={(event) => drop(event, index)}
        ondragend={end}
        onkeydown={(event) => shortcut(event, index)}
        oncontextmenu={(event) => menu(event, pin, index)}
      >
        <span class="cover"><Artwork artwork={pin.artwork} size={22} /></span>
        <span class="truncate">{pin.title}</span>
      </a>
      {#if app.cloud.phase === 'signedIn'}
        <button class="icon-button menu" aria-label="More for pinned {pin.title}" aria-haspopup="menu"
          onclick={(event) => menu(event, pin, index)}>
          <Ellipsis size={15} />
        </button>
      {/if}
    </li>
  {/each}
</ul>
<span class="visually-hidden" role="status">{status}</span>

<style>
  li {
    position: relative;
  }

  .menu {
    position: absolute;
    right: 0;
    top: 0;
    width: 30px;
    height: 30px;
    color: var(--dim);
  }

  @media (hover: hover) {
    li:not(:hover):not(:focus-within) .menu {
      opacity: 0;
    }
  }

  a {
    display: flex;
    align-items: center;
    gap: 9px;
    min-height: 30px;
    padding: 0 32px 0 9px;
    border-radius: 7px;
  }

  a:hover,
  a.current {
    background: var(--fill);
  }

  a.drop-target {
    outline: 1px solid var(--accent);
    outline-offset: -1px;
  }

  .cover {
    --artwork-radius: 4px;
    flex: 0 0 22px;
    margin-left: -3px;
  }

  @media (max-width: 767px) {
    a {
      min-height: 44px;
      padding-right: 45px;
    }
    .menu { width: 44px; height: 44px; }
  }
</style>
