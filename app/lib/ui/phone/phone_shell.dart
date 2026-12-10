// Last modified: 2026-12-10--0844
import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../artwork/artwork_resolver.dart';
import '../../artwork/picker_seams.dart' show ArtworkServices;
import '../../model/activity_model.dart';
import '../../model/library_model.dart';
import '../../model/playlist_store.dart';
import '../../model/track.dart';
import '../../player/player_service.dart';
import '../app_theme.dart';
import 'app_background.dart';
import '../queue_view.dart';
import 'side_nav_rail.dart';
import 'now_playing_page.dart';
import 'phone_activity_strip.dart';
import 'phone_feed.dart';
import 'browse_views.dart' show PlaylistsView;
import 'phone_search_page.dart';
import 'track_list_page.dart';
import '../../sync/sync_engine.dart' show SyncReport;
import '../sync_view.dart';

/// The phone shell's body views, one per Drawer entry. [library] is the
/// feed (home, built in); production (main.dart) supplies every other
/// view's body via [PhoneShell.viewBuilders] -- the P3 browse views plus
/// the Settings page (`phone_settings_view.dart`).
enum PhoneView { library, queue, folders, artists, albums, playlists, settings }

/// App-global "switch the shell to this view" request bus. The full-screen
/// player's bottom shortcut bar (now_playing_page.dart's `_navBar`) lives on
/// a pushed ROUTE above the shell, with no constructor path back to the
/// shell's private view state -- so it pops itself and posts the target view
/// here, and the live shell listens and switches. Nulled by the handler, so
/// the same view can be requested again later.
final ValueNotifier<PhoneView?> phoneShellNavRequest =
    ValueNotifier<PhoneView?>(null);

/// The view the shell is showing, mirrored for pages pushed over it (the
/// now-playing page's side rail highlights it).
final ValueNotifier<PhoneView> phoneShellCurrentView = ValueNotifier<PhoneView>(
  PhoneView.library,
);

/// Bumped by a page pushed over the shell (the now-playing side rail) to ask
/// the shell to open search after that page pops.
final ValueNotifier<int> phoneShellSearchRequest = ValueNotifier<int>(0);

extension PhoneViewInfo on PhoneView {
  /// Drawer entry text AND the AppBar title while the view is active.
  String get label => switch (this) {
    PhoneView.library => 'Library',
    PhoneView.queue => 'Queue',
    PhoneView.folders => 'Folders',
    PhoneView.artists => 'Artists',
    PhoneView.albums => 'Albums',
    PhoneView.playlists => 'Playlists',
    PhoneView.settings => 'Settings',
  };

  IconData get icon => switch (this) {
    PhoneView.library => Icons.library_music_outlined,
    PhoneView.queue => Icons.playlist_play,
    PhoneView.folders => Icons.folder_outlined,
    PhoneView.artists => Icons.person_outline,
    PhoneView.albums => Icons.album_outlined,
    PhoneView.playlists => Icons.queue_music_outlined,
    PhoneView.settings => Icons.settings_outlined,
  };
}

/// The Android phone chrome (Plan 2b): Scaffold + AppBar (hamburger /
/// current-view title / search icon), a navigation Drawer that switches the
/// body between [PhoneView]s, the feed as the home view, and a
/// bottom-of-screen mini-player slot. Reuses the desktop's
/// [LibraryModel]/[PlayerService] unchanged.
///
/// Two injectable builder slots keep this file decoupled from the concrete
/// view/player widgets (main.dart owns the production wiring):
///
/// - [miniPlayerBuilder]: rendered as the bottom of the Scaffold's
///   bottomNavigationBar column. Defaults to nothing ([SizedBox.shrink]);
///   production passes the P2 MiniPlayer (which itself renders empty until
///   a track is loaded, like the desktop NowPlayingBar). [activity], when
///   supplied, renders [PhoneActivityStrip] just above it in that same
///   column -- the phone's answer to the desktop's persistent ActivityBar.
/// - [viewBuilders]: per-[PhoneView] body builders. Production fills EVERY
///   non-library entry (P3's Folders/Artists/Albums/Playlists views and
///   the Settings page); [PhoneView.library] always uses the built-in live
///   feed. A view left without an entry (only possible in tests that
///   construct a bare PhoneShell) falls back to a defensive placeholder.
class PhoneShell extends StatefulWidget {
  final LibraryModel library;
  final PlayerService player;

  /// Feed/search row tap handler; defaults to [PlayerService.playFrom]
  /// (tap = play, the phone idiom). Injectable so widget tests can spy
  /// without constructing a real media_kit Player.
  final PlayTrackCallback? onPlayTrack;

  /// Feed/search row long-press handler; production wires the real track
  /// context sheet (Add to playlist / View details -- see main.dart, which
  /// closes it over the library's PlaylistStore). Required: there is no
  /// meaningful default without a store to add to.
  final TrackLongPressCallback onTrackLongPress;

  /// Mini-player slot -- see the class doc.
  final WidgetBuilder? miniPlayerBuilder;

  /// Background jobs (sync, tag reading, artwork work), shown above the
  /// mini-player as [PhoneActivityStrip]. Null hides the strip entirely --
  /// matches the desktop's [ActivityBar], which is likewise optional in
  /// bare test builds that construct a shell without one.
  final ActivityModel? activity;

  /// Per-view body overrides -- see the class doc.
  final Map<PhoneView, WidgetBuilder> viewBuilders;

  /// Artwork chain, forwarded to the full-screen player this shell opens.
  final ArtworkResolver? artworkResolver;

  /// Forwarded to the full-screen player's overflow ("more") button, which
  /// reuses the existing track context sheet. Null keeps that button a
  /// harmless no-op, exactly like [NowPlayingPage]'s own default.
  final PlaylistStore? store;
  final ArtworkServices? artwork;

  /// Whether tapping a song opens the full-screen player on top of playing
  /// it. On by default; widget tests that only want to observe the play
  /// callback turn it off rather than dealing with a pushed route.
  final bool openNowPlayingOnPlay;

  /// LAN-sync seams, so the drawer can offer a one-tap "Sync now" directly
  /// rather than making the user go Settings -> Sync -> Sync now. Setting
  /// sync UP is a rare, settings-shaped task; RUNNING one is routine, and
  /// burying the routine action three taps deep was reported as digging.
  /// Null (non-Android, or any test that doesn't wire sync) simply omits
  /// the entry.
  final SyncUiSeams? syncUi;

  const PhoneShell({
    super.key,
    required this.library,
    required this.player,
    this.onPlayTrack,
    required this.onTrackLongPress,
    this.miniPlayerBuilder,
    this.activity,
    this.viewBuilders = const {},
    this.artworkResolver,
    this.store,
    this.artwork,
    this.openNowPlayingOnPlay = true,
    this.syncUi,
  });

  @override
  State<PhoneShell> createState() => _PhoneShellState();
}

class _PhoneShellState extends State<PhoneShell> {
  PhoneView _view = PhoneView.library;

  /// Drawer views the user came through, oldest first, NOT including the
  /// current one.
  ///
  /// Switching drawer views changes state rather than pushing a route, so
  /// without this the system Back button found nothing to pop and closed the
  /// app -- from Albums, from Settings, from anywhere but the feed. Back has
  /// to unwind this the same way it unwinds a route stack.
  final List<PhoneView> _viewHistory = [];

  /// So Back can tell whether the drawer is open. The drawer is not a
  /// Navigator route, and this shell's PopScope sits above the Scaffold, so
  /// without this check Back would skip past an open drawer and change the
  /// view underneath it -- two levels for one press.
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// A drawer-initiated sync is in flight -- see [_syncNowTile].
  bool _syncing = false;

  /// Whether the drawer's Playlists / Folders sections are unfolded.
  /// Folded by default, matching the desktop sidebar: the drawer's job
  /// at rest is to get you to a place, not to list an inventory.
  bool _playlistsOpen = false;
  bool _foldersOpen = false;

  @override
  void initState() {
    super.initState();
    phoneShellNavRequest.addListener(_onNavRequest);
    phoneShellSearchRequest.addListener(_onSearchRequest);
  }

  @override
  void dispose() {
    phoneShellNavRequest.removeListener(_onNavRequest);
    phoneShellSearchRequest.removeListener(_onSearchRequest);
    super.dispose();
  }

  void _onSearchRequest() {
    if (mounted) _openSearch(context);
  }

  void _onNavRequest() {
    final v = phoneShellNavRequest.value;
    if (v == null) return;
    // Null it BEFORE acting: the write re-fires this listener (guarded by
    // the null check above), and leaves the bus clean for the next request.
    phoneShellNavRequest.value = null;
    _selectView(v);
  }

  PlayTrackCallback get _rawPlay =>
      widget.onPlayTrack ?? widget.player.playFrom;

  /// Tapping a song plays it AND opens the full-screen player.
  ///
  /// It used to only start playback and leave you looking at the list, with
  /// the now-playing screen reachable solely by then noticing the strip at
  /// the bottom and tapping that. Going into the song is what tapping a song
  /// means on a phone; the mini-player is for getting back to it later.
  void _playAndOpen(List<Track> tracks, int index) {
    _rawPlay(tracks, index);
    if (widget.openNowPlayingOnPlay) {
      Navigator.of(context).push(
        NowPlayingPage.route(
          player: widget.player,
          artworkResolver: widget.artworkResolver,
          library: widget.library,
          store: widget.store,
          artwork: widget.artwork,
        ),
      );
    }
  }

  PlayTrackCallback get _onPlay => _playAndOpen;

  void _selectView(PhoneView view) {
    if (view == _view) return;
    setState(() {
      _viewHistory.add(_view);
      _view = view;
    });
    phoneShellCurrentView.value = view;
  }

  /// Back: exactly one level, and never out of the app.
  Future<void> _handleBack() async {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return;
    }
    if (_viewHistory.isNotEmpty) {
      setState(() => _view = _viewHistory.removeLast());
      phoneShellCurrentView.value = _view;
      return;
    }
    // At the root. Step aside rather than tearing the app down -- see
    // [moveAppToBackground] for why that distinction matters here.
    await moveAppToBackground();
  }

  Widget _body(BuildContext context) {
    final override = widget.viewBuilders[_view];
    if (override != null) return override(context);
    if (_view == PhoneView.queue) {
      return QueueView(
        player: widget.player,
        artworkResolver: widget.artworkResolver,
      );
    }
    if (_view == PhoneView.library) {
      return PhoneFeedView(
        library: widget.library,
        onPlay: _onPlay,
        onLongPress: widget.onTrackLongPress,
      );
    }
    // Defensive fallback only: production (main.dart) supplies a builder
    // for every non-library view, so this is reachable solely from tests
    // that construct a bare PhoneShell.
    return const Center(child: Text('coming soon'));
  }

  Widget _drawerTile(BuildContext context, PhoneView view) {
    return ListTile(
      key: Key('phone-drawer-${view.name}'),
      leading: Icon(view.icon, size: 20),
      title: Text(view.label),
      // Active entry highlight: `selected` paints the app theme's
      // selectedTileColor (AppColors.selectionFill) with ink text, same
      // treatment as the desktop sidebar's active playlist row.
      selected: view == _view,
      onTap: () {
        _selectView(view);
        Navigator.of(context).pop(); // close the drawer
      },
    );
  }

  /// The persistent footer: how big the library is, and the one button
  /// that brings it up to date.
  ///
  /// ONE button, deliberately. It used to be two -- a local rescan and
  /// a sync -- which read as "two refresh buttons" and begged the
  /// question the second one could not answer: why would you re-read
  /// what is already on the phone? A sync does that anyway; the engine
  /// finishes every run by rescanning the library, so this single
  /// button both pulls from the NAS and surfaces whatever arrived.
  Widget _footer(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.library,
      builder: (context, _) {
        final count = widget.library.allTracks.length;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.panelBg,
            border: Border(top: BorderSide(color: AppColors.hairline)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
            child: Row(
              children: [
                Text(
                  '$count ${count == 1 ? 'track' : 'tracks'}',
                  key: const Key('phone-footer-count'),
                  style: TextStyle(fontSize: 12, color: AppColors.inkSecondary),
                ),
                const Spacer(),
                if (widget.syncUi != null)
                  IconButton(
                    key: const Key('phone-footer-sync'),
                    tooltip: 'Sync from the NAS',
                    iconSize: 20,
                    visualDensity: VisualDensity.compact,
                    // Greyed out mid-run rather than hidden: a control
                    // that vanishes while you are looking at it reads
                    // as a glitch, and the activity strip above already
                    // narrates the run.
                    onPressed: _syncing ? null : _syncNow,
                    icon: _syncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A folding drawer section header -- the phone's copy of the desktop
  /// sidebar's, chevron and all.
  Widget _drawerSection({
    required Key key,
    required String label,
    required bool open,
    required VoidCallback onToggle,
  }) {
    return ListTile(
      key: key,
      leading: Icon(open ? Icons.expand_more : Icons.chevron_right, size: 20),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      onTap: onToggle,
    );
  }

  /// Indent for a row inside a section, so the two sections line up with
  /// each other the way the desktop's do.
  static const _sectionRowPadding = EdgeInsets.only(left: 36, right: 16);

  /// The playlists themselves, each opening its own track list -- the
  /// same page the Playlists view pushes, so a playlist is one tap from
  /// the drawer instead of three.
  List<Widget> _playlistRows(BuildContext context) {
    final store = widget.store;
    final playlists = widget.library.playlists;
    if (playlists.isEmpty) {
      return [
        const ListTile(
          dense: true,
          contentPadding: _sectionRowPadding,
          title: Text('No playlists yet'),
        ),
      ];
    }
    return [
      for (final pl in playlists)
        ListTile(
          key: Key('phone-playlist-${pl.name}'),
          dense: true,
          contentPadding: _sectionRowPadding,
          leading: const Icon(Icons.queue_music, size: 18),
          title: Text(pl.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: store == null
              ? null
              : () {
                  Navigator.of(context).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TrackListPage(
                        title: pl.name,
                        library: widget.library,
                        store: store,
                        artwork: widget.artwork,
                        player: widget.player,
                        onPlayTrack: _onPlay,
                        tracksOf: (lib) =>
                            PlaylistsView.playlistTracks(lib, pl.name),
                      ),
                    ),
                  );
                },
        ),
    ];
  }

  /// The library roots, each opening the Folders view already inside it.
  List<Widget> _folderRows(BuildContext context) {
    final roots = widget.library.folderNames;
    if (roots.isEmpty) {
      return [
        const ListTile(
          dense: true,
          contentPadding: _sectionRowPadding,
          title: Text('No folders yet'),
        ),
      ];
    }
    return [
      for (final root in roots)
        ListTile(
          key: Key('phone-folder-${p.basename(root)}'),
          dense: true,
          contentPadding: _sectionRowPadding,
          leading: const Icon(Icons.folder_outlined, size: 18),
          title: Text(
            p.basename(root),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () {
            widget.library.showFolderRoot(root);
            _selectView(PhoneView.folders);
            Navigator.of(context).pop();
          },
        ),
    ];
  }

  /// One-tap sync, straight from the drawer. Progress shows in the
  /// activity strip and the notification exactly as it does for a sync
  /// started from the Sync page; the same report dialog ends it.
  Widget _syncNowTile(BuildContext context) {
    return ListTile(
      key: const Key('drawer-sync-now'),
      leading: _syncing
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync, size: 20),
      title: Text(_syncing ? 'Syncing…' : 'Sync now'),
      // Disabled mid-run: a second concurrent sync would race the first
      // over the same files and manifest.
      onTap: _syncing ? null : _syncNow,
    );
  }

  Future<void> _syncNow() async {
    final seams = widget.syncUi;
    if (seams == null || _syncing) return;
    // Close the drawer via the scaffold key rather than the tile's own
    // BuildContext: that context belongs to the drawer being dismissed, so
    // holding it across the (minutes-long) sync and then showing a dialog
    // with it would be using a dead element. The shell's own State.context
    // outlives the run, which is what the report dialog needs.
    _scaffoldKey.currentState?.closeDrawer();
    setState(() => _syncing = true);
    final messenger = ScaffoldMessenger.of(context);
    SyncReport? report;
    try {
      report = await seams.runSync();
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Sync failed — $e')));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
    final finished = report;
    if (finished == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => SyncReportDialog(report: finished),
    );
  }

  void _openSearch(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhoneSearchPage(
          library: widget.library,
          onPlayTrack: _onPlay,
          onTrackLongPress: widget.onTrackLongPress,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Never pop automatically: at the root that would finish the activity,
      // and on a non-library view there is no route to pop anyway -- the
      // view is state, so Back has to be handled here or it closes the app.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_handleBack());
      },
      child: Stack(
        children: [
          Scaffold(
            key: _scaffoldKey,
            appBar: AppBar(
              title: Text(_view.label),
              actions: [
                // The side rail's pill carries search on the Duo; a second
                // one up here is just clutter (owner, 2026-12-10).
                if (sideRailWidth(context) == null)
                  IconButton(
                    key: const Key('phone-search'),
                    icon: const Icon(Icons.search),
                    tooltip: 'Search',
                    onPressed: () => _openSearch(context),
                  ),
              ],
            ),
            drawer: Drawer(
              // Wider than Material's 304 default -- reported live as "too
              // small" together with the rest of the phone chrome; the wider
              // panel also keeps the (now larger, see buildAppTheme's phone
              // ramp) entry text from feeling cramped against the edge.
              width: 340,
              child: SafeArea(
                child: ListView(
                  children: [
                    // Same shape as the desktop sidebar: Library, then the
                    // two folding sections, then the browse views that only
                    // the phone has.
                    _drawerTile(context, PhoneView.library),
                    _drawerTile(context, PhoneView.queue),
                    _drawerSection(
                      key: const Key('phone-section-playlists'),
                      label: 'Playlists',
                      open: _playlistsOpen,
                      onToggle: () =>
                          setState(() => _playlistsOpen = !_playlistsOpen),
                    ),
                    if (_playlistsOpen) ..._playlistRows(context),
                    _drawerSection(
                      key: const Key('phone-section-folders'),
                      label: 'Folders',
                      open: _foldersOpen,
                      onToggle: () =>
                          setState(() => _foldersOpen = !_foldersOpen),
                    ),
                    if (_foldersOpen) ..._folderRows(context),
                    _drawerTile(context, PhoneView.artists),
                    _drawerTile(context, PhoneView.albums),
                    const Divider(height: 1),
                    _drawerTile(context, PhoneView.settings),
                    if (widget.syncUi != null) _syncNowTile(context),
                  ],
                ),
              ),
            ),
            body: _body(context),
            // SafeArea(top: false): on a gesture-navigation phone the system
            // draws its home pill over the bottom of the window, which sat
            // right on top of the activity strip and the mini-player's progress
            // line (reported live -- the status panel looked clipped). Padding
            // by the bottom inset lifts the panel clear of it; `top: false`
            // leaves the AppBar's own inset handling alone.
            // The colour goes OUTSIDE the SafeArea so it also paints the
            // gesture-bar inset underneath. With it inside, the footer sat
            // on panelBg and the strip below it showed the scaffold's own
            // background -- two tones across the bottom of the phone, with
            // the seam landing in the middle of what reads as one bar.
            bottomNavigationBar: ColoredBox(
              color: AppColors.panelBg,
              child: SafeArea(
                top: false,
                // iOS: no home-bar strip under the footer (owner request).
                bottom: !Platform.isIOS,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.activity != null)
                      PhoneActivityStrip(activity: widget.activity!),
                    widget.miniPlayerBuilder?.call(context) ??
                        const SizedBox.shrink(),
                    _footer(context),
                  ],
                ),
              ),
            ),
          ),
          SideNavRail(
            current: _view,
            onSelect: _selectView,
            onSearch: () => _openSearch(context),
          ),
        ],
      ),
    );
  }
}
