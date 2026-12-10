// Last modified: 2026-12-10--1314
// iOS: hand a track's file to the system (Files app, Open In menu).
// Native side: ios/Runner/AppDelegate.swift, FilesChannel.
import 'package:flutter/services.dart';

const _channel = MethodChannel('fooplayer/files');

/// Opens the Files app at the folder holding [filePath].
Future<bool> showInFilesApp(String filePath) => _call('showInFiles', filePath);

/// Shows the system Open In menu for [filePath] (VLC and other players).
Future<bool> openInOtherApp(String filePath) => _call('openIn', filePath);

Future<bool> _call(String method, String filePath) async {
  try {
    return await _channel.invokeMethod<bool>(method, {'path': filePath}) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
