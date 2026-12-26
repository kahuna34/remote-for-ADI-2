import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../../app_settings.dart';
import '../../desktop/host_interface.dart';
import '../../desktop/browser_interface.dart';
import '../../desktop/desktop_compact_scale.dart';
import '../../desktop/desktop_windows.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';
import '../source_option.dart';

bool get usesDesktopPopups => kIsWeb
    ? browserUsesDesktopInterface
    : hostHasInterface && AppSettings.instance.desktopDesign;

ThemeData desktopPopupTheme(BuildContext context) => Theme.of(context).copyWith(
  textTheme: Theme.of(context).textTheme.copyWith(
    bodyMedium: dts(13),
    bodyLarge: dts(15),
    titleMedium: dts(15, weight: 600),
    titleSmall: dts(13, weight: 600),
    labelLarge: dts(13, weight: 600),
  ),
  listTileTheme: ListTileThemeData(
    titleTextStyle: dts(13),
    subtitleTextStyle: dts(11, color: Palette.muted),
    iconColor: Palette.muted,
  ),
  textButtonTheme: TextButtonThemeData(
    style: TextButton.styleFrom(
      textStyle: dts(13, weight: 600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      textStyle: dts(13, weight: 600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      textStyle: dts(13, weight: 600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  ),
  elevatedButtonTheme: ElevatedButtonThemeData(
    style: ElevatedButton.styleFrom(
      textStyle: dts(13, weight: 600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  ),
  iconButtonTheme: IconButtonThemeData(
    style: IconButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  ),
  segmentedButtonTheme: SegmentedButtonThemeData(
    style: ButtonStyle(
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
    ),
  ),
  dialogTheme: DialogThemeData(
    titleTextStyle: dts(20, weight: 600),
    contentTextStyle: dts(15, color: Palette.muted, height: 1.4),
    backgroundColor: Palette.surf,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: Palette.line),
    ),
  ),
  hoverColor: Palette.amber.withValues(alpha: 0.09),
  popupMenuTheme: PopupMenuThemeData(
    color: Palette.surf,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(6),
      side: const BorderSide(color: Palette.line),
    ),
  ),
);

/// Keeps the original sheet and its callbacks on Compact/mobile.
/// Desktop content is bounded, scrollable and keyboard-dismissable.
Future<T?> showDesktopPopup<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool? showDragHandle,
  BoxConstraints? constraints,
  double width = 560,
  Rect? anchor,
}) {
  if (!usesDesktopPopups) {
    return showModalBottomSheet<T>(
      context: context,
      builder: builder,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      constraints: constraints,
    );
  }
  return showDesktopDialog<T>(
    context: context,
    barrierColor: Colors.black38,
    builder: (ctx) => Theme(
      data: desktopPopupTheme(ctx),
      child: LayoutBuilder(
        builder: (ctx, box) {
          final w = math.min(width, box.maxWidth - 32);
          final h = box.maxHeight - 48;
          final content = Material(
            key: const ValueKey('desktop-popup'),
            color: Palette.surf,
            elevation: 16,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Palette.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: h),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: IconButton(
                      tooltip: tr('Schließen'),
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                      child: builder(ctx),
                    ),
                  ),
                ],
              ),
            ),
          );
          if (anchor == null) {
            return Center(
              child: SizedBox(width: w, child: content),
            );
          }
          return CustomSingleChildLayout(
            delegate: _DesktopPopupPosition(anchor),
            child: SizedBox(width: w, child: content),
          );
        },
      ),
    ),
  );
}

Rect desktopPopupAnchor(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  final overlay =
      Navigator.of(
            context,
            rootNavigator: true,
          ).overlay!.context.findRenderObject()!
          as RenderBox;
  final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
  final bottomRight = box.localToGlobal(
    box.size.bottomRight(Offset.zero),
    ancestor: overlay,
  );
  final scale = math.min(
    overlay.size.width / desktopShellSize.width,
    overlay.size.height / desktopShellSize.height,
  );
  final offset = Offset(
    (overlay.size.width - desktopShellSize.width * scale) / 2,
    (overlay.size.height - desktopShellSize.height * scale) / 2,
  );
  return Rect.fromPoints(
    (topLeft - offset) / scale,
    (bottomRight - offset) / scale,
  );
}

class _DesktopPopupPosition extends SingleChildLayoutDelegate {
  const _DesktopPopupPosition(this.anchor);
  final Rect anchor;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.max(0, constraints.maxWidth - 32),
        maxHeight: math.max(0, constraints.maxHeight - 48),
      );
  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final left = (anchor.right - childSize.width).clamp(
      16.0,
      math.max(16.0, size.width - childSize.width - 16),
    );
    final below = anchor.bottom + 8;
    final top = below + childSize.height <= size.height - 16
        ? below
        : (anchor.top - childSize.height - 8).clamp(
            16.0,
            math.max(16.0, size.height - childSize.height - 16),
          );
    return Offset(left.toDouble(), top.toDouble());
  }

  @override
  bool shouldRelayout(_DesktopPopupPosition oldDelegate) =>
      anchor != oldDelegate.anchor;
}

Future<T?> showDesktopDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
}) => showDialog<T>(
  context: context,
  barrierDismissible: barrierDismissible,
  barrierColor: barrierColor,
  builder: (ctx) => usesDesktopPopups
      ? DesktopDialogCanvas(
          child: Theme(
            data: desktopPopupTheme(ctx),
            child: Builder(builder: builder),
          ),
        )
      : builder(ctx),
);

/// Dialog routes live above the fitted app. Give them the same fixed canvas.
class DesktopDialogCanvas extends StatelessWidget {
  const DesktopDialogCanvas({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: FittedBox(
      child: SizedBox.fromSize(
        size: desktopShellSize,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: desktopShellSize,
            padding: EdgeInsets.zero,
            viewPadding: EdgeInsets.zero,
            viewInsets: EdgeInsets.zero,
          ),
          child: child,
        ),
      ),
    ),
  );
}

/// Shared title, spacing and bounded reading/work area, without a page route.
class DesktopDialogBody extends StatelessWidget {
  const DesktopDialogBody({
    super.key,
    required this.title,
    required this.child,
    this.width = 1120,
    this.height = 740,
    this.footer,
    this.actions = const [],
    this.onClose,
    this.canClose = true,
  });
  final Widget title, child;
  final double width, height;
  final Widget? footer;
  final List<Widget> actions;
  final VoidCallback? onClose;
  final bool canClose;
  @override
  Widget build(BuildContext context) => Center(
    child: Material(
      key: const ValueKey('desktop-dialog'),
      color: Palette.surf,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Palette.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: DefaultTextStyle(
                      style: dts(20, weight: 600),
                      child: title,
                    ),
                  ),
                  ...actions,
                  IconButton(
                    tooltip: tr('Schließen'),
                    onPressed: canClose
                        ? onClose ?? () => Navigator.pop(context)
                        : null,
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: child),
            ?footer,
          ],
        ),
      ),
    ),
  );
}

/// Existing content and callbacks are shared; only the outer chrome changes.
class DesignPageFrame extends StatelessWidget {
  const DesignPageFrame({
    super.key,
    this.appBar,
    required this.body,
    this.bottomNavigationBar,
    this.desktop = false,
    this.width = 1120,
  });
  final AppBar? appBar;
  final Widget body;
  final Widget? bottomNavigationBar;
  final bool desktop;
  final double width;
  @override
  Widget build(BuildContext context) => desktop
      ? DesktopDialogBody(
          title: appBar?.title ?? const SizedBox.shrink(),
          width: width,
          actions: appBar?.actions ?? const [],
          footer: bottomNavigationBar,
          child: body,
        )
      : Scaffold(
          appBar: appBar,
          body: body,
          bottomNavigationBar: bottomNavigationBar,
        );
}

Future<T?> showDesignPage<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  if (!usesDesktopPopups) {
    return Navigator.push<T>(context, MaterialPageRoute<T>(builder: builder));
  }
  final windows = DesktopWindowScope.maybeOf(context);
  return showDesktopDialog<T>(
    context: context,
    builder: (ctx) => windows == null
        ? builder(ctx)
        : DesktopWindowScope(
            windows: windows,
            child: Builder(builder: builder),
          ),
  );
}

class DesktopSelection<T> extends StatelessWidget {
  const DesktopSelection({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });
  final T value;
  final List<DesktopChoiceItem<T>> items;
  final ValueChanged<T>? onChanged;
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      for (final item in items)
        SourceOption(
          reason: item.disabledReason,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: value == item.value
                  ? Palette.amber
                  : Palette.text,
              disabledForegroundColor: item.disabledReason != null
                  ? Palette.text
                  : null,
              backgroundColor: item.disabledReason != null ? Palette.bg : null,
              side: BorderSide(
                color: item.enabled && value == item.value
                    ? Palette.amber
                    : Palette.line,
              ),
            ),
            onPressed: onChanged == null || !item.enabled
                ? null
                : () => onChanged!(item.value),
            child: Text(
              item.label,
              style: dts(12).copyWith(
                decoration: item.disabledReason != null
                    ? TextDecoration.lineThrough
                    : null,
              ),
            ),
          ),
        ),
    ],
  );
}

class DesktopSettingsGroup extends StatelessWidget {
  const DesktopSettingsGroup({
    super.key,
    required this.title,
    required this.children,
  });
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(title, style: dts(14, weight: 600, color: Palette.amber)),
      const SizedBox(height: 12),
      ...children,
    ],
  );
}

/// Two bounded work areas share the same list content with the mobile page.
class DesignSplitList extends StatelessWidget {
  const DesignSplitList({
    super.key,
    required this.children,
    required this.splitBefore,
    this.padding = const EdgeInsets.all(16),
  });
  final List<Widget> children;
  final bool Function(Widget) splitBefore;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) {
    if (!usesDesktopPopups) {
      return ListView(padding: padding, children: children);
    }
    final split = children.indexWhere(splitBefore);
    if (split < 0) return ListView(padding: padding, children: children);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: padding,
            children: children.take(split).toList(),
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: ListView(
            padding: padding,
            children: children.skip(split).toList(),
          ),
        ),
      ],
    );
  }
}

class DesktopChoiceItem<T> {
  const DesktopChoiceItem(
    this.value,
    this.label, {
    this.enabled = true,
    this.disabledReason,
  });
  final T value;
  final String label;
  final bool enabled;
  final String? disabledReason;
}

Future<T?> showDesktopChoice<T>({
  required BuildContext context,
  required String title,
  required T? value,
  required List<DesktopChoiceItem<T>> items,
  Rect? anchor,
  Widget? Function(BuildContext, DesktopChoiceItem<T>)? trailingBuilder,
}) => showDesktopPopup<T>(
  context: context,
  width: 380,
  anchor: anchor,
  isScrollControlled: items.any((item) => item.disabledReason != null),
  builder: (ctx) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Text(title, style: dts(16, weight: 600)),
        ),
        for (final item in items)
          SourceOption(
            reason: item.disabledReason,
            child: ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              enabled: item.enabled,
              selected: item.enabled && item.value == value,
              tileColor: item.disabledReason != null ? Palette.bg : null,
              selectedTileColor: Palette.amber.withValues(alpha: 0.08),
              title: Text(
                item.label,
                style:
                    dts(
                      13,
                      color: item.enabled || item.disabledReason != null
                          ? Palette.text
                          : Palette.muted,
                    ).copyWith(
                      decoration: item.disabledReason != null
                          ? TextDecoration.lineThrough
                          : null,
                    ),
              ),
              subtitle: item.disabledReason == null
                  ? null
                  : Text(
                      item.disabledReason!,
                      style: dts(11, color: Palette.muted),
                    ),
              trailing:
                  trailingBuilder?.call(ctx, item) ??
                  (item.value == value
                      ? const Icon(Icons.check, size: 18, color: Palette.amber)
                      : null),
              onTap: item.enabled ? () => Navigator.pop(ctx, item.value) : null,
            ),
          ),
      ],
    ),
  ),
);

class DesktopDropdown<T> extends StatelessWidget {
  const DesktopDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.label,
    this.valueLabel,
    this.compact = false,
  });
  final T? value;
  final List<DesktopChoiceItem<T>> items;
  final ValueChanged<T>? onChanged;
  final String? label;

  /// Reported values can have a label without being selectable menu items.
  final String? valueLabel;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final text =
        valueLabel ??
        items.where((i) => i.value == value).firstOrNull?.label ??
        '—';
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, compact ? 30 : 34),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
        side: const BorderSide(color: Palette.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onChanged == null
          ? null
          : () async {
              final picked = await showDesktopChoice(
                context: context,
                title: label ?? text,
                value: value,
                items: items,
                anchor: desktopPopupAnchor(context),
              );
              if (picked != null && context.mounted) onChanged?.call(picked);
            },
      child: Row(
        children: [
          Expanded(
            child: Text(
              label == null ? text : '$label · $text',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: dts(compact ? 11 : 12),
            ),
          ),
          SizedBox(width: compact ? 4 : 10),
          const Icon(Icons.expand_more, size: 16, color: Palette.muted),
        ],
      ),
    );
  }
}
