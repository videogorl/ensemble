<script lang="ts">
  import ExternalLink from 'lucide-svelte/icons/external-link'

  const links = [
    { title: 'Help & Support', href: 'https://ensemble.videogorl.me' },
    { title: 'Privacy Policy', href: 'https://ensemble.videogorl.me/privacy-policy/' },
  ]
</script>

<section aria-labelledby="privacy">
  <h2 id="privacy">Privacy</h2>
  <p class="dim">
    This browser keeps your sign-ins, music list, play queue, recent searches and settings so Ensemble opens where you left
    off. It talks straight to Plex and iCloud, and none of it goes to an Ensemble server.
  </p>
  <p class="dim">Disconnecting Plex removes your music, queue and searches from this browser.</p>
</section>

<section aria-labelledby="about">
  <h2 id="about">About &amp; Help</h2>
  <div class="row">
    <div class="text"><b>Version</b></div>
    <span class="dim">{import.meta.env.VITE_APP_VERSION}</span>
  </div>
  {#each links as { title, href } (href)}
    <a class="row" {href} target="_blank" rel="noopener">
      <span class="text"><b>{title}</b></span>
      <ExternalLink size={16} aria-label="Opens in a new tab" />
    </a>
  {/each}
  <p class="notice dim">
    Plex and the Plex logo are trademarks of Plex and used under license. Apple Music is a trademark of Apple Inc.
  </p>
</section>

<style>
  p {
    max-width: 60ch;
    text-wrap: pretty;
  }

  p + p {
    margin-top: 8px;
  }

  a :global(.lucide) {
    color: var(--dim);
  }

  .notice {
    margin-top: 14px;
    font-size: var(--text-small);
  }
</style>
