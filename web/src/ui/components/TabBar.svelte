<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import { isWithin, moreDestinations, tabDestinations } from './destinations'

  const app = useApp()
  const selected = (href: string) =>
    isWithin(app.router.path, href) ||
    (href === paths.more && moreDestinations.some((destination) => isWithin(app.router.path, destination.href)))
</script>

<nav aria-label="Main">
  {#each tabDestinations as { href, title, icon: Icon } (href)}
    <a class={{ selected: selected(href) }} aria-current={selected(href) ? 'page' : undefined} {href}>
      <Icon size={21} stroke-width={1.8} />{title}
    </a>
  {/each}
</nav>

<style>
  nav {
    position: fixed;
    z-index: 20;
    right: 12px;
    bottom: calc(12px + env(safe-area-inset-bottom));
    left: 12px;
    display: none;
    height: 58px;
    border: 1px solid var(--line);
    border-radius: 29px;
    background: var(--glass);
    backdrop-filter: blur(24px) saturate(1.6);
    box-shadow: var(--shadow-raised);
  }

  a {
    display: grid;
    flex: 1;
    place-content: center;
    justify-items: center;
    gap: 2px;
    border-radius: 29px;
    color: var(--glass-dim);
    font-size: 0.6875rem;
  }

  .selected {
    color: var(--accent-text);
    font-weight: 600;
  }

  a:focus-visible {
    outline-offset: -4px;
  }

  @media (max-width: 767px) {
    nav {
      display: flex;
    }
  }
</style>
