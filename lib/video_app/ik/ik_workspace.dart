import 'package:flutter/material.dart';

import '../../l10n/ik_strings.dart';
import '../../l10n/ik_workspace_strings.dart';
import '../../l10n/video_strings.dart';
import 'ik_theme.dart';
import 'ik_version.dart';
import 'ik_windows_preview.dart';

class IkDesktopWorkspace extends StatelessWidget {
  const IkDesktopWorkspace({
    super.key,
    required this.index,
    required this.onSelect,
    required this.pages,
    required this.playbackBar,
    required this.onAccount,
    this.alignToDesign = false,
    this.mobileKeyboardLayout = false,
    this.onSearch,
    this.routeBody,
    this.showRouteBody = false,
    this.fullPage = false,
    this.suspendHiddenPlaybackBar = false,
    this.searchPageOnly = false,
    this.searchBelowTitle = false,
    this.songPageMaxWidth,
    this.routeContentMaxWidth,
  });
  final int index;
  final ValueChanged<int> onSelect;
  final List<Widget> pages;
  final Widget playbackBar;
  final VoidCallback onAccount;
  final bool alignToDesign;
  final bool mobileKeyboardLayout;
  final ValueChanged<String>? onSearch;
  final Widget? routeBody;
  final bool showRouteBody;
  final bool fullPage;
  final bool suspendHiddenPlaybackBar;
  final bool searchPageOnly;
  final bool searchBelowTitle;
  final double? songPageMaxWidth, routeContentMaxWidth;
  static const labels = [
    IkWorkspaceStrings.discovery,
    VideoStrings.search,
    IkWorkspaceStrings.library,
    IkStrings.history,
    IkWorkspaceStrings.settings,
  ];
  static const icons = [
    Icons.home_outlined,
    Icons.search_rounded,
    Icons.library_music_outlined,
    Icons.history_rounded,
    Icons.settings_outlined,
  ];

  Widget _nav(BuildContext context, int value, {bool compact = false}) {
    final selected = index == value;
    final color = selected
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final icon = SizedBox(
      width: 22,
      height: 22,
      child: Center(child: Icon(icons[value], size: 20, color: color)),
    );
    final text = Text(
      labels[value],
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        height: 1.35,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: color,
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      label: labels[value],
      child: Tooltip(
        message: labels[value],
        child: Material(
          color: selected
              ? Theme.of(context).colorScheme.surface
              : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          child: InkWell(
            key: ValueKey('ik-workspace-nav-$value'),
            borderRadius: BorderRadius.circular(9),
            onTap: () => onSelect(value),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 4 : 12,
                vertical: compact ? 9 : 13,
              ),
              child: compact
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [icon, const SizedBox(height: 5), text],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        icon,
                        const SizedBox(width: 12),
                        Expanded(child: text),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _brand({bool compact = false}) => Row(
    children: [
      Image.asset(
        IkTheme.icon,
        width: compact ? 30 : 36,
        height: compact ? 30 : 36,
      ),
      const SizedBox(width: 9),
      Flexible(
        child: Text(
          IkVersion.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? 18 : 20,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );

  List<Widget> _pageChildren() => alignToDesign
      ? [
          for (final page in pages.indexed)
            Overlay.wrap(
              key: ValueKey('ik-workspace-page-overlay-${page.$1}'),
              clipBehavior: Clip.none,
              child: _constrainContent(
                page.$2,
                page.$1 >= 1 && page.$1 <= 3 ? songPageMaxWidth : null,
              ),
            ),
        ]
      : pages;

  Widget _constrainContent(Widget child, double? maxWidth) =>
      songPageMaxWidth == null && routeContentMaxWidth == null
      ? child
      : Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth ?? double.infinity),
            child: SizedBox.expand(child: child),
          ),
        );

  Widget _keyboardChrome(Widget child, bool hidden) =>
      mobileKeyboardLayout ? Offstage(offstage: hidden, child: child) : child;

  Widget _navigationOverlay(Widget child) => routeBody == null
      ? child
      // 导航隐藏时一起移除提示浮层，避免继续提交已离开语义树的提示文字。
      : Overlay.wrap(clipBehavior: Clip.none, child: child);

  Widget _fitSidebar(Widget navigation) => ikWindowsPagePreviewEnabled
      ? CustomScrollView(
          primary: false,
          slivers: [
            SliverFillRemaining(hasScrollBody: false, child: navigation),
          ],
        )
      : navigation;

  Widget _content() {
    final primary = IndexedStack(index: index, children: _pageChildren());
    if (routeBody == null) return primary;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: showRouteBody,
          child: TickerMode(enabled: !showRouteBody, child: primary),
        ),
        Offstage(
          offstage: !showRouteBody,
          // Navigator仍需完成退场动画，才能销毁页面并注销草稿保护。
          child: _constrainContent(routeBody!, routeContentMaxWidth),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final keyboardVisible =
        mobileKeyboardLayout &&
        !wide &&
        MediaQuery.viewInsetsOf(context).bottom > 0;
    final sidebar = Theme.of(context).colorScheme.primary
        .withValues(alpha: .035);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          children: [
            if (!wide)
              Offstage(
                offstage: fullPage,
                child: _keyboardChrome(
                  _navigationOverlay(
                    Container(
                      color: sidebar,
                      padding: const EdgeInsets.fromLTRB(16, 10, 12, 0),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(child: _brand(compact: true)),
                              IconButton(
                                key: const ValueKey('ik-workspace-nav-4'),
                                tooltip: IkWorkspaceStrings.settings,
                                onPressed: () => onSelect(4),
                                icon: const Icon(
                                  Icons.settings_outlined,
                                  size: 20,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey('ik-workspace-account'),
                                tooltip: IkWorkspaceStrings.connect,
                                onPressed: onAccount,
                                icon: const Icon(
                                  Icons.person_outline_rounded,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              for (var i = 0; i < 4; i++)
                                Expanded(
                                  child: _nav(context, i, compact: true),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  keyboardVisible,
                ),
              ),
            Expanded(
              key: const ValueKey('ik-workspace-persistent-body'),
              child: Row(
                children: [
                  if (wide)
                    Offstage(
                      offstage: fullPage,
                      child: _navigationOverlay(
                        Container(
                          width: MediaQuery.sizeOf(context).width >= 1100
                              ? 204
                              : 168,
                          color: sidebar,
                          padding: const EdgeInsets.fromLTRB(16, 28, 16, 18),
                          child: _fitSidebar(
                            Column(
                              children: [
                                _brand(),
                                const SizedBox(height: 36),
                                for (var i = 0; i < 4; i++)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 5),
                                    child: _nav(context, i),
                                  ),
                                const Spacer(),
                                _nav(context, 4),
                                const SizedBox(height: 18),
                                const Divider(height: 1),
                                InkWell(
                                  key: const ValueKey('ik-workspace-account'),
                                  onTap: onAccount,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 16,
                                      horizontal: 4,
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        const SizedBox(
                                          width: 30,
                                          height: 30,
                                          child: Center(
                                            child: Icon(
                                              Icons.person_outline_rounded,
                                              size: 20,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        const Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                IkWorkspaceStrings.connect,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  height: 1.4,
                                                ),
                                              ),
                                              SizedBox(height: 3),
                                              Text(
                                                IkWorkspaceStrings.sync,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  height: 1.4,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: alignToDesign && onSearch != null
                        ? Column(
                            children: [
                              if (!(searchBelowTitle && index == 1))
                                Offstage(
                                  offstage:
                                      fullPage ||
                                      (searchPageOnly &&
                                          (index == 0 ||
                                              index == 2 ||
                                              index == 3 ||
                                              (ikWindowsPagePreviewEnabled &&
                                                  index == 4))),
                                  child: _WorkspaceTopBar(
                                    location: labels[index],
                                    onSearch: onSearch!,
                                    showLocation:
                                        !(searchPageOnly && index == 1),
                                    showSearch:
                                        !searchPageOnly ||
                                        (index == 1 && !showRouteBody),
                                  ),
                                ),
                              Expanded(child: _content()),
                            ],
                          )
                        : _content(),
                  ),
                ],
              ),
            ),
            if (routeBody != null && ikWindowsPagePreviewEnabled)
              Visibility(
                visible: !fullPage && !keyboardVisible,
                maintainState: true,
                child: playbackBar,
              )
            else
              Offstage(
                offstage: fullPage,
                child: TickerMode(
                  enabled: !(suspendHiddenPlaybackBar && fullPage),
                  child: routeBody == null
                      ? _keyboardChrome(playbackBar, keyboardVisible)
                      // 隐藏主栏时一并隐藏Slider的OverlayPortal，避免独立播放器
                      // 浮层关闭后把无父引用的主栏语义节点重新提交给Windows。
                      : Overlay.wrap(
                          clipBehavior: Clip.none,
                          child: _keyboardChrome(playbackBar, keyboardVisible),
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceTopBar extends StatefulWidget {
  const _WorkspaceTopBar({
    required this.location,
    required this.onSearch,
    required this.showSearch,
    this.showLocation = true,
  });
  final String location;
  final ValueChanged<String> onSearch;
  final bool showSearch;
  final bool showLocation;

  @override
  State<_WorkspaceTopBar> createState() => _WorkspaceTopBarState();
}

class _WorkspaceTopBarState extends State<_WorkspaceTopBar> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
        final stacked = constraints.maxWidth < 480 * scale;
        final location = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 7),
            Text(
              widget.location,
              key: const ValueKey('ik-workspace-location'),
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ],
        );
        final search = TextField(
          key: const ValueKey('ik-workspace-search'),
          controller: _query,
          textInputAction: TextInputAction.search,
          onSubmitted: widget.onSearch,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: IkStrings.searchHint,
            hintMaxLines: 1,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(minWidth: 38),
            filled: true,
            fillColor: colors.surface,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: colors.outlineVariant.withValues(alpha: .55),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: colors.outlineVariant.withValues(alpha: .55),
              ),
            ),
          ),
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            padding: EdgeInsets.symmetric(
              vertical: !widget.showSearch || stacked ? 14 : 20,
            ),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: colors.outlineVariant.withValues(alpha: .45),
                ),
              ),
            ),
            child: !widget.showLocation
                ? Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: SizedBox(
                      width: stacked ? double.infinity : 300 * scale,
                      child: search,
                    ),
                  )
                : !widget.showSearch
                ? location
                : stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [location, const SizedBox(height: 10), search],
                  )
                : Row(
                    children: [
                      location,
                      const Spacer(),
                      SizedBox(
                        width: (300 * scale).clamp(
                          0,
                          constraints.maxWidth * .64,
                        ),
                        child: search,
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
