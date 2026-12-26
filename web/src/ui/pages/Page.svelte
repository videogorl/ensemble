<script lang="ts">
  import BrowseColumns from '../components/BrowseColumns.svelte'
  import { useApp } from '../state/app.svelte'
  import AlbumPage from './AlbumPage.svelte'
  import AlbumsPage from './AlbumsPage.svelte'
  import ArtistPage from './ArtistPage.svelte'
  import ArtistsPage from './ArtistsPage.svelte'
  import FavoritesPage from './FavoritesPage.svelte'
  import GenrePage from './GenrePage.svelte'
  import GenresPage from './GenresPage.svelte'
  import HomePage from './HomePage.svelte'
  import HiddenPage from './HiddenPage.svelte'
  import MoodPage from './MoodPage.svelte'
  import MorePage from './MorePage.svelte'
  import NotFoundPage from './NotFoundPage.svelte'
  import PlaylistPage from './PlaylistPage.svelte'
  import PlaylistsPage from './PlaylistsPage.svelte'
  import SearchPage from './SearchPage.svelte'
  import SettingsPage from './SettingsPage.svelte'
  import SignedOutPage from './SignedOutPage.svelte'
  import StatsPage from './StatsPage.svelte'
  import SongsPage from './SongsPage.svelte'

  const lists = {
    home: HomePage,
    albums: AlbumsPage,
    artists: ArtistsPage,
    songs: SongsPage,
    genres: GenresPage,
    playlists: PlaylistsPage,
    favorites: FavoritesPage,
    hidden: HiddenPage,
    search: SearchPage,
    settings: SettingsPage,
    stats: StatsPage,
    more: MorePage,
  }
  const details = { albums: AlbumPage, artists: ArtistPage, genres: GenrePage, moods: MoodPage, playlists: PlaylistPage }

  const signedOutPages: unknown[] = [SettingsPage, MorePage]

  const app = useApp()
  const section = $derived(app.router.segments[0] ?? 'home')
  const cloudStats = $derived(section === 'stats' && (app.cloud.phase === 'signedIn' || app.cloud.phase === 'paused'))
  const id = $derived(app.router.segments.length === 2 ? app.router.segments[1] : undefined)
  const List = $derived(app.router.segments.length < 2 ? lists[section as keyof typeof lists] : undefined)
  const Detail = $derived(id ? details[section as keyof typeof details] : undefined)
</script>

{#if app.browseSection}
  {#key app.browseSection}
    <BrowseColumns section={app.browseSection} selectedID={id}>
      {#snippet detail()}
        {#key app.router.pageKey}{#if Detail && id}<Detail {id} />{/if}{/key}
      {/snippet}
    </BrowseColumns>
  {/key}
{:else}
  {#key app.router.pageKey}
    {#if app.signedOut && !cloudStats && (Detail || (List && !signedOutPages.includes(List)))}<SignedOutPage {section} />
    {:else if Detail && id}<Detail {id} />{:else if List}<List />{:else}<NotFoundPage />{/if}
  {/key}
{/if}
