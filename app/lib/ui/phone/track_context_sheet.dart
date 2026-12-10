// Last modified: 2026-12-10--0844
//
// Phone track long-press context sheet (Plan 2b, task P3): the phone
// counterpart of the desktop row's right-click menu, with the plan's two
// actions -- Add to playlist / View details. Deliberately has NO
// "View in folder"/explorer entry -- that is a desktop-only affordance
// (there is no File Explorer on Android; the plan pins this).
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../artwork/artwork_picker.dart';
import '../../artwork/picker_seams.dart';
import '../../model/library_model.dart';
import '../../model/playlist_store.dart';
import '../../model/track.dart';
import '../../platform/system_files.dart';
import '../../player/player_service.dart';
import '../app_theme.dart';
import '../playlist_dialogs.dart';
import 'phone_shell.dart' show PhoneView, phoneShellNavRequest;
import 'track_list_page.dart' show formatTrackDuration, trackSubtitle;

/// Sentinel the playlist-picker sheet pops with when "New playlist…" is
/// chosen -- a private type so it can never collide with a real playlist
/// name, however creatively one is named.
class _NewPlaylistChoice {
  const _NewPlaylistChoice();
}

const _newPlaylist = _NewPlaylistChoice();

/// One labeled row of the details dialog ([showTrackDetailsDialog]);
/// rendered only when [value] is non-empty, so unknown fields (blank
/// artist/album, null duration) leave no dangling empty line.
Widget _detailRow(String label, String value) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: TextStyle(fontSize: 13, color: AppColors.inkSecondary),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(fontSize: 14.5, color: AppColors.ink),
          ),
        ),
      ],
    ),
  );
}

/// "monthly / 2014-07" for a track at <root>/monthly/2014-07/x.mp3 when the
/// root is ".../monthly" -- the root folder's name, then the folders inside.
String trackFolderLabel(Track track) {
  final rootName = track.rootPath.isEmpty
      ? ''
      : p.basename(track.rootPath.replaceAll(RegExp(r'[\\/]+$'), ''));
  final dirs = track.relPath.split('/')..removeLast();
  return [rootName, ...dirs].where((s) => s.isNotEmpty).join(' / ');
}

/// The context sheet's "View details" dialog: [track]'s metadata --
/// title / artist / album / duration / on-disk path -- read-only. The path
/// is the app-wide resolution rule `p.join(rootPath, relPath)` (see
/// [Track.rootPath]); shown for reference even though there's no explorer
/// to open it in on Android.
Future<void> showTrackDetailsDialog(
  BuildContext context, {
  required Track track,
}) {
  // Friendly location: the library folder's own name and the folders
  // inside it -- not the phone's long sandbox path.
  final folder = trackFolderLabel(track);
  final file = p.posix.basename(track.relPath);
  final duration = formatTrackDuration(track.durationMs);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('track-details-dialog'),
      title: Text(track.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (track.artist.isNotEmpty) _detailRow('Artist', track.artist),
          if (track.album.isNotEmpty) _detailRow('Album', track.album),
          if (duration.isNotEmpty) _detailRow('Duration', duration),
          _detailRow('Folder', folder),
          _detailRow('File', file),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// Shows the phone track context sheet for [track]: a header line naming
/// the track, then the plan's two actions -- "Add to playlist ▸" and
/// "View details". Add to playlist opens a second sheet listing every
/// merged playlist (plus "New playlist…", which runs the shared name
/// dialog and creates before adding) and appends [track] via
/// [PlaylistStore.addTrack]. View details opens [showTrackDetailsDialog].
/// Store failures surface through the shared [showPlaylistError] SnackBar
/// path; nothing here touches the models directly.
///
/// [artwork] (Plan 4 task A3) adds a third item, "Album artwork", which
/// pushes the shared picker full-screen ([ArtworkPickerPage]) -- the phone
/// counterpart of the desktop row menu's "Album artwork...". Null (the
/// default) omits the item, exactly like [TrackListView.artwork]; MERGE
/// passes the one [ArtworkServices] built in `main.dart`.
Future<void> showTrackContextSheet(
  BuildContext context, {
  required Track track,
  required LibraryModel library,
  required PlaylistStore store,
  ArtworkServices? artwork,
  PlayerService? player,
}) async {
  // Captured before the first sheet opens -- see showPlaylistError's doc
  // (desktop's ui/track_list.dart uses the same discipline).
  final messenger = ScaffoldMessenger.of(context);
  final subtitle = trackSubtitle(track);
  final action = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            enabled: false,
            title: Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: subtitle.isEmpty
                ? null
                : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const Divider(height: 1),
          // Queue first: it is the action you reach for mid-listen, and it
          // costs nothing to change your mind about.
          if (player != null) ...[
            ListTile(
              key: const Key('sheet-play-next'),
              leading: const Icon(Icons.playlist_play),
              title: const Text('Play next'),
              onTap: () => Navigator.of(ctx).pop('play-next'),
            ),
            ListTile(
              key: const Key('sheet-add-to-queue'),
              leading: const Icon(Icons.queue),
              title: const Text('Add to queue'),
              onTap: () => Navigator.of(ctx).pop('add-to-queue'),
            ),
            const Divider(height: 1),
          ],
          ListTile(
            key: const Key('sheet-add-to-playlist'),
            leading: const Icon(Icons.playlist_add),
            title: const Text('Add to playlist'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(ctx).pop('add-to-playlist'),
          ),
          ListTile(
            key: const Key('sheet-view-in-folder'),
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('View in folder'),
            subtitle: Text(
              trackFolderLabel(track),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => Navigator.of(ctx).pop('view-in-folder'),
          ),
          if (Platform.isIOS)
            ListTile(
              key: const Key('sheet-open-in'),
              leading: const Icon(Icons.ios_share),
              title: const Text('Open in…'),
              subtitle: const Text('VLC or another app'),
              onTap: () => Navigator.of(ctx).pop('open-in'),
            ),
          ListTile(
            key: const Key('sheet-view-details'),
            leading: const Icon(Icons.info_outline),
            title: const Text('View details'),
            onTap: () => Navigator.of(ctx).pop('view-details'),
          ),
          if (artwork != null)
            ListTile(
              key: const Key('sheet-album-artwork'),
              leading: const Icon(Icons.image_outlined),
              title: const Text('Album artwork'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(ctx).pop('album-artwork'),
            ),
        ],
      ),
    ),
  );
  if (action == 'play-next' || action == 'add-to-queue') {
    if (player == null) return; // unreachable; items not shown
    if (action == 'play-next') {
      await player.playNext([track]);
    } else {
      await player.addToQueue([track]);
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          action == 'play-next'
              ? 'Playing next: ${track.title}'
              : 'Queued: ${track.title}',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
    return;
  }
  if (!context.mounted) return;
  if (action == 'open-in') {
    await openInOtherApp(trackFilePath(track));
    return;
  }
  if (action == 'view-in-folder' && Platform.isIOS) {
    // On iOS this means the real folder, in the Files app.
    final ok = await showInFilesApp(trackFilePath(track));
    if (ok || !context.mounted) return;
  }
  if (action == 'view-in-folder') {
    library.revealTrackFolder(track);
    // Back to the shell (the sheet may have come from Now Playing or a
    // pushed track list), then switch it to Folders.
    Navigator.of(context).popUntil((r) => r.isFirst);
    phoneShellNavRequest.value = PhoneView.folders;
    return;
  }
  if (action == 'view-details') {
    await showTrackDetailsDialog(context, track: track);
    return;
  }
  if (action == 'album-artwork') {
    if (artwork == null) return; // unreachable; item not shown
    await pushArtworkPickerPage(context, track: track, services: artwork);
    return;
  }
  if (action != 'add-to-playlist') return;

  final choice = await showModalBottomSheet<Object>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final pl in library.playlists)
            ListTile(
              key: Key('sheet-playlist-${pl.name}'),
              leading: const Icon(Icons.queue_music),
              title: Text(
                pl.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.of(ctx).pop(pl.name),
            ),
          ListTile(
            key: const Key('sheet-new-playlist'),
            leading: const Icon(Icons.add),
            title: const Text('New playlist…'),
            onTap: () => Navigator.of(ctx).pop(_newPlaylist),
          ),
        ],
      ),
    ),
  );
  if (choice == null) return;

  String target;
  if (choice is _NewPlaylistChoice) {
    // Genuinely needs a live context for the name dialog's Navigator.
    if (!context.mounted) return;
    final name = await showPlaylistNameDialog(context, store: store);
    if (name == null) return;
    try {
      await store.createPlaylist(name);
    } on PlaylistStoreException catch (e) {
      showPlaylistError(messenger, e);
      return;
    }
    target = name;
  } else {
    target = choice as String;
  }
  // No further context needed -- proceeds (and reports via [messenger])
  // even if [context] became unmounted while a prior sheet/dialog was open.
  try {
    await store.addTrack(target, track.contentId);
  } on PlaylistStoreException catch (e) {
    showPlaylistError(messenger, e);
  }
}
