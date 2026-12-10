// Last modified: 2026-12-10--0051
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'phone_shell.dart' show PhoneView, PhoneViewInfo;

/// The views the side rail offers -- the same five as the now-playing
/// shortcut bar it replaces. Search sits under them, last in the capsule.
const kSideRailViews = [
  PhoneView.library,
  PhoneView.queue,
  PhoneView.folders,
  PhoneView.artists,
  PhoneView.playlists,
];

const Color _kCapsule = Color(0xFF2C2C2E);
const Color _kActiveDisc = Color(0xFF0E0E10);
const double _kCapsuleWidth = 50;
const double _kBottomGap = 14;

/// Width of the right-hand system inset when it is wide enough to host the
/// rail -- the iPhone Duo, whose status column sits on the right edge and
/// leaves the rest of that strip empty. Null everywhere else.
double? sideRailWidth(BuildContext context) {
  if (!Platform.isIOS) return null;
  final right = MediaQuery.paddingOf(context).right;
  return right >= 40 ? right : null;
}

/// The Duo side rail: one rounded dark capsule at the bottom of the right
/// status column, view icons stacked with search last. The current view is
/// the accent colour on a darker disc (same shape as CalibReader's rail).
class SideNavRail extends StatelessWidget {
  const SideNavRail({
    super.key,
    required this.current,
    required this.onSelect,
    required this.onSearch,
  });

  final PhoneView? current;
  final ValueChanged<PhoneView> onSelect;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final width = sideRailWidth(context);
    if (width == null) return const SizedBox.shrink();
    return Positioned(
      right: 0,
      bottom: _kBottomGap,
      width: width,
      child: Center(
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            key: const Key('side-nav-rail'),
            width: _kCapsuleWidth,
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: _kCapsule,
              borderRadius: BorderRadius.circular(_kCapsuleWidth / 2),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final v in kSideRailViews)
                  _RailButton(
                    key: Key('side-nav-${v.name}'),
                    icon: v.icon,
                    tooltip: v.label,
                    active: v == current,
                    onTap: () => onSelect(v),
                  ),
                _RailButton(
                  key: const Key('side-nav-search'),
                  icon: Icons.search,
                  tooltip: 'Search',
                  active: false,
                  onTap: onSearch,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  const _RailButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: Container(
          width: 44,
          height: 44,
          margin: const EdgeInsets.symmetric(vertical: 3),
          decoration: active
              ? const BoxDecoration(color: _kActiveDisc, shape: BoxShape.circle)
              : null,
          child: Icon(
            icon,
            size: 26,
            color: active ? AppColors.accent : Colors.white,
          ),
        ),
      ),
    );
  }
}
