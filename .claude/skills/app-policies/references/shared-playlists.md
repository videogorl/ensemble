# Shared Playlists Policy

A Shared Playlist is a playlist in its owner's iCloud that mixes songs from any
source. It is private until the owner shares it with other people, who each need
an Apple Account. It has no server, source, or Core Data entity. Code calls it
`CloudPlaylist`.

## Ownership And Availability

- The owner's iCloud private database is the truth; a participant reads and
  writes the same records through their shared database. Device files are a
  cache rebuilt from iCloud. Editing needs a signed-in iCloud account, iCloud Sync on, and
  a connection; edits are online-only and change the list only after CloudKit
  confirms. The saved copy stays readable when sync is off or the network is down.
- Create options are hidden when iCloud is signed out or iCloud Sync is off, and
  disabled until the account check finishes.
- A Shared Playlist is its own playlist type. It never merges with a source
  playlist or another Shared Playlist, even with the same name, and has no source
  key, pin, hide, rating, or download.
- Delete asks first and removes the playlist from iCloud on all the owner's
  devices and for everyone it is shared with.

## Songs And Playback

- An item records the song (title, artist, album, numbers, duration) plus optional
  hints to a Plex or Apple Music copy. It never stores a source key or merge key.
- Where a song was added from never decides where it plays. The copy is chosen at
  tap time, with the merged-library matcher and this device's Preferred Libraries
  order, among enabled, unhidden sources. The choice is never saved.
- Playback uses the first copy that can play now; if none can, the best copy
  shows its own reason. A saved hint counts only when it names the same song.
- Apple Music copies need Apple Music authorization. Catalogue-only copies also
  need a current subscription; unknown counts as none, and library rows then rank
  after every non-Apple copy that can play now.
- Apple Music is looked up only when it is eligible, outranks the best copy, and
  has no copy of its own: then only in the user's Apple Music library, by exact
  title with an exact merge-key match. The catalogue is searched only when no copy
  of any kind exists. Neither lookup writes library rows, and an error or timeout
  is never recorded as a miss.
- A song with no available copy stays visible and removable, shows why, and is
  skipped when the playlist is queued.
- The Mac plays Plex copies only. Apple TV views and plays, but cannot play
  library-only Apple songs.

## Sharing

- Only the owner shares, changes who has access, stops sharing, and deletes.
  Sharing goes through the system sharing sheet: invited people or anyone with
  the link, each view-only or able to edit. Participants cannot share onward.
- An editor can add songs, remove any song, and rename the playlist. A view-only
  participant changes nothing: edits are refused on the device without a
  request, and the playlist is not offered in Add to Playlist. When the share
  cannot be read, access is view-only.
- The share covers the playlist record and the songs parented to it, so every
  song is saved under its playlist record and iCloud itself stops anyone but
  the owner deleting the playlist. Sharing first parents any older songs.
- Participants receive every song with its hints. A hint to someone else's
  library is only a hint: each device still chooses its own copy.
- A joined playlist is a separate playlist from any the user owns, even with the
  same name. Its row says who it is from, and its page who shared it.
- Joining needs iCloud Sync on and a signed-in account; otherwise nothing is
  accepted. A join that cannot read the playlist yet is "joined, still loading",
  never "no longer shared". The owner opening their own link opens their playlist.
- Leave asks first and removes the playlist from the participant's devices only.
  Apple TV does not offer Leave.
- When the owner stops sharing, removes the participant, or deletes the
  playlist, it leaves the participant's devices and its open page closes, with
  one notice. Leaving on this device shows no notice.
- Work on a joined playlist re-checks the signed-in account before each write.

## iCloud Accounts

- Every edit carries the account generation of the screen that began it. An edit
  begun under another account is refused, never retried automatically, and never
  publishes results from the old account, even if the same user signs back in.
- An account change hides the old account's rows and open page at once. They
  return only from that account's own cache after it is verified.
- Signing out keeps the last confirmed copy visible and turns editing off.
- An outcome CloudKit did not make clear is reported as unconfirmed and triggers a
  refresh. A create with an unclear outcome may leave a duplicate title.

## Absence And Failure

- Cached playlist data is deleted only on authoritative evidence: a zone deletion
  from the database feed or a complete listing that omits it. The private and
  shared databases are judged separately. A failed read,
  missing zone on one read, or malformed answer keeps the cache and retries.
- A complete read with a missing or invalid root removes the cached playlist.
  Newer-schema playlists are read-only, including Delete. Unreadable items are skipped.
- A definite root save rejection triggers best-effort cleanup of the fresh zone.
