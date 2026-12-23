import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show BrowserContextMenu;
import 'package:material_ui/material_ui.dart';

/// Claim only secondary clicks before SelectionArea can select a word on
/// press. Wait for release to open the menu, including on a trackpad.
class _MenuTap extends TapGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

class RowActions extends StatefulWidget {
  const RowActions({super.key, required this.onMenu, required this.child});

  final ValueChanged<Offset> onMenu;
  final Widget child;

  @override
  State<RowActions> createState() => _RowActionsState();
}

class _RowActionsState extends State<RowActions> {
  bool _hovered = false;

  @override
  void dispose() {
    if (kIsWeb && _hovered) BrowserContextMenu.enableContextMenu();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        _MenuTap: GestureRecognizerFactoryWithHandlers<_MenuTap>(_MenuTap.new, (tap) {
          tap.onSecondaryTapDown = (_) => ContextMenuController.removeAny();
          tap.onSecondaryTapUp = (details) => widget.onMenu(details.globalPosition);
        }),
      },
      child: widget.child,
    );
    if (!kIsWeb) return row;
    return MouseRegion(
      onEnter: (_) {
        _hovered = true;
        BrowserContextMenu.disableContextMenu();
      },
      onExit: (_) {
        _hovered = false;
        BrowserContextMenu.enableContextMenu();
      },
      child: row,
    );
  }
}

Future<T?> showRowMenu<T>(BuildContext context, Offset globalPosition, List<PopupMenuEntry<T>> items) {
  final overlay = Navigator.of(context, rootNavigator: true).overlay!.context.findRenderObject()! as RenderBox;
  final point = overlay.globalToLocal(globalPosition);
  return showMenu<T>(
    context: context,
    useRootNavigator: true,
    position: RelativeRect.fromSize(point & Size.zero, overlay.size),
    items: items,
  );
}
