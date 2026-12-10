// Last modified: 2026-12-10--0829
// Long-press "View in folder" + the friendly folder label in View details.
import 'package:flutter_test/flutter_test.dart';
import 'package:fooplayer_app/model/library_model.dart';
import 'package:fooplayer_app/model/track.dart';
import 'package:fooplayer_app/ui/phone/track_context_sheet.dart';

Track _t(String root, String rel) => Track(
  contentId: rel,
  relPath: rel,
  rootPath: root,
  dateAdded: DateTime.utc(2026),
  title: rel,
  artist: 'a',
  album: 'b',
);

void main() {
  const root = '/var/mobile/Containers/Data/Application/X/Documents/music/monthly';
  final deep = _t(root, '2014-07/Thomas Jack - Tropical House Vol.5.mp3');
  final flat = _t(root, 'loose.mp3');

  test('folder label is the library folder name, not the sandbox path', () {
    expect(trackFolderLabel(deep), 'monthly / 2014-07');
    expect(trackFolderLabel(flat), 'monthly');
  });

  test('revealTrackFolder opens the pane at the track\'s folder', () {
    final lib = LibraryModel();
    lib.allTracks = [deep, flat, _t('/x/albums', 'A/1.mp3')];
    lib.revealTrackFolder(deep);
    expect(lib.folderPath, [root, '2014-07']);
    lib.revealTrackFolder(flat);
    expect(lib.folderPath, [root]);
  });
}
