<script lang="ts">
  import Check from 'lucide-svelte/icons/check'
  import { useApp } from '../state/app.svelte'
  import type { MenuItem } from '../state/overlays.svelte'

  const edge = 8
  const app = useApp()
  const menu = $derived(app.overlays.menu)
  let element = $state<HTMLElement>()
  let place = $state({ left: 0, top: 0 })

  const items = () => [...(element?.querySelectorAll<HTMLElement>('[role^=menuitem]') ?? [])]

  $effect(() => {
    if (!menu || !element) return
    const { offsetWidth, offsetHeight } = element
    const left = menu.alignEnd ? menu.x - offsetWidth : menu.x
    const fitsBelow = menu.y + offsetHeight + edge <= innerHeight
    place = {
      left: Math.max(edge, Math.min(left, innerWidth - offsetWidth - edge)),
      top: fitsBelow ? menu.y : Math.max(edge, Math.min(menu.y - offsetHeight, innerHeight - offsetHeight - edge)),
    }
    items()[0]?.focus({ preventScroll: true })
  })

  function choose(item: MenuItem) {
    app.overlays.closeMenu()
    item.run()
  }

  function handleKeydown(event: KeyboardEvent) {
    event.stopPropagation()
    const all = items()
    const current = all.indexOf(document.activeElement as HTMLElement)
    const destinations: Record<string, number> = {
      ArrowDown: (current + 1) % all.length,
      ArrowUp: (current - 1 + all.length) % all.length,
      Home: 0,
      End: all.length - 1,
    }
    if (event.key in destinations) {
      event.preventDefault()
      all[destinations[event.key]].focus()
    } else if (event.key === 'Escape' || event.key === 'Tab') {
      event.preventDefault()
      app.overlays.closeMenu()
    } else if (event.key.length === 1 && event.key !== ' ') {
      const letter = event.key.toLocaleLowerCase()
      const ordered = [...all.slice(current + 1), ...all.slice(0, current + 1)]
      ordered.find((item) => item.textContent?.trim().toLocaleLowerCase().startsWith(letter))?.focus()
    }
  }

  function closeFromOutside(event: Event) {
    if (menu && !element?.contains(event.target as Node)) app.overlays.closeMenu({ restoreFocus: false })
  }
</script>

<svelte:window
  onresize={() => app.overlays.closeMenu({ restoreFocus: false })}
  onwheel={closeFromOutside}
  onblur={() => app.overlays.closeMenu({ restoreFocus: false })}
/>

{#if menu}
  <div
    class="shield"
    role="presentation"
    onclick={() => app.overlays.closeMenu()}
    oncontextmenu={(event) => {
      event.preventDefault()
      app.overlays.closeMenu()
    }}
  ></div>
  <div
    class="menu"
    role="menu"
    tabindex="-1"
    aria-label={menu.title}
    bind:this={element}
    style:left="{place.left}px"
    style:top="{place.top}px"
    onkeydown={handleKeydown}
  >
    {#each menu.groups as group}
      <div class="group" role="group" aria-label={group.heading}>
        {#if group.heading}<div class="heading truncate" aria-hidden="true">{group.heading}</div>{/if}
        {#each group.items as item}
          {const Icon = $derived(item.icon)}
          <button
            role={item.checked === undefined ? 'menuitem' : 'menuitemcheckbox'}
            aria-checked={item.checked}
            tabindex="-1"
            onclick={() => choose(item)}
          >
            <span class="icon">
              {#if Icon}<Icon size={16} />{:else if item.checked}<Check size={16} />{/if}
            </span>
            <span class="label">{item.label}</span>
            {#if Icon && item.checked}<Check size={16} />{/if}
          </button>
        {/each}
      </div>
    {/each}
  </div>
{/if}

<style>
  .shield {
    position: fixed;
    z-index: 60;
    inset: 0;
  }

  .menu {
    position: fixed;
    z-index: 61;
    min-width: 210px;
    max-width: calc(100vw - 16px);
    max-height: calc(100dvh - 16px);
    padding: 5px;
    overflow: auto;
    border: 1px solid var(--line);
    border-radius: 12px;
    background: var(--glass);
    backdrop-filter: blur(24px) saturate(1.6);
    box-shadow: var(--shadow-raised);
    color: var(--ink);
  }

  .group + .group {
    margin-top: 5px;
    padding-top: 5px;
    border-top: 1px solid var(--line);
  }

  .heading {
    padding: 3px 12px 3px 8px;
    color: var(--glass-dim);
    font-size: var(--text-small);
    font-weight: 600;
  }

  button {
    display: flex;
    gap: 9px;
    align-items: center;
    width: 100%;
    min-height: 30px;
    padding: 0 12px 0 8px;
    border-radius: 7px;
  }

  button:focus {
    outline: none;
    background: var(--accent-fill);
    color: var(--on-accent);
  }

  @media (hover: hover) {
    button:hover:not(:focus) {
      background: var(--fill);
    }
  }

  .label {
    flex: 1;
  }

  .icon {
    display: grid;
    place-items: center;
    width: 18px;
  }

  @media (pointer: coarse) {
    button {
      min-height: 44px;
    }
  }
</style>
