import 'package:material_ui/material_ui.dart';

import 'bridge.dart';
import 'cards.dart';
import 'model.dart';
import 'paper.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    required this.bridge,
    required this.history,
    required this.onSend,
    required this.onPhoto,
    required this.onText,
    required this.onDraft,
    required this.onOpen,
    required this.onAction,
    super.key,
  });
  final Bridge bridge;
  final bool history;
  final VoidCallback onSend, onPhoto, onText;
  final ValueChanged<Draft> onDraft;
  final ValueChanged<Entry> onOpen;
  final Future<void> Function(Entry, EntryAction) onAction;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  EntryKind? _filter;
  bool _expanded = false;
  bool _showDrafts = false;
  Bridge get bridge => widget.bridge;

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.history;
    final theme = Theme.of(context);
    final entries = _entries();
    final counts = <String, int>{};
    for (final item in bridge.entries) {
      counts[item.id] = (counts[item.id] ?? 0) + 1;
    }
    final ownTransfers = bridge.transfers.values
        .where(
          (item) => item.downloading
              ? item.status == TransferStatus.failed ||
                    item.status == TransferStatus.cancelled
              : item.status != TransferStatus.done,
        )
        .toList(growable: false);
    return LayoutBuilder(
      builder: (context, constraints) {
        final recent = constraints.maxHeight < 650 ? 3 : 4;
        final displayed = entries.length > recent && !history && !_expanded
            ? entries.take(recent).toList()
            : entries;
        final layout =
            bridge.personal[history ? 'historyView' : 'homeView'] as String? ??
            'list';
        final grid =
            layout == 'grid' &&
            constraints.maxWidth >= 610 &&
            MediaQuery.textScalerOf(context).scale(16) <= 20;
        final group =
            history &&
            bridge.personal['groupDays'] == true &&
            (bridge.personal['sort'] == null ||
                ['new', 'old'].contains(bridge.personal['sort']));
        final compact =
            bridge.personal['compact'] == true || layout == 'compact';
        final large =
            bridge.personal['elementSize'] == 'large' || layout == 'large';
        final rows = <({String? day, Entry entry})>[];
        String? previous;
        for (final item in displayed) {
          final current = dateLabel(context, item.modified);
          rows.add((
            day: group && current != previous ? current : null,
            entry: item,
          ));
          previous = current;
        }

        Widget card(Entry item) => EntryCard(
          key: ValueKey(item.revision),
          entry: item,
          bridge: bridge,
          onOpen: () => widget.onOpen(item),
          onAction: (action) => widget.onAction(item, action),
          compact: compact,
          large: large,
          showPreview: bridge.personal['showTextPreview'] != false,
          quickTextActions: !history,
          conflict: (counts[item.id] ?? 0) > 1,
        );

        return RefreshIndicator(
          onRefresh: bridge.refresh,
          child: CustomScrollView(
            controller: _scroll,
            key: PageStorageKey(history ? 'history' : 'latest'),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(3, 8, 3, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        history ? 'История' : 'Главная',
                        style: theme.textTheme.headlineLarge,
                      ),
                      if (!history) ...[
                        const SizedBox(height: 19),
                        _LibraryActions(
                          widget.onSend,
                          widget.onPhoto,
                          widget.onText,
                        ),
                        if (bridge.drafts.isNotEmpty) ...[
                          const SizedBox(height: 15),
                          _draftPanel(),
                        ],
                        if (ownTransfers.isNotEmpty) ...[
                          const SizedBox(height: 18),
                          Text('Передачи', style: theme.textTheme.titleLarge),
                          const SizedBox(height: 8),
                          ...ownTransfers
                              .take(8)
                              .map(
                                (item) => Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: TransferCard(bridge, item),
                                ),
                              ),
                          if (ownTransfers.length > 8)
                            TextButton(
                              onPressed: () => paperDialog<void>(
                                context,
                                (context) => AlertDialog(
                                  title: const Text('Передачи'),
                                  content: SizedBox(
                                    width: 550,
                                    height: 430,
                                    child: ListView.builder(
                                      itemCount: ownTransfers.length,
                                      itemBuilder: (context, i) =>
                                          TransferCard(bridge, ownTransfers[i]),
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(context),
                                      child: const Text('Закрыть'),
                                    ),
                                  ],
                                ),
                              ),
                              child: const Text('Все передачи'),
                            ),
                        ],
                        const SizedBox(height: 25),
                        Text(
                          'Последние передачи',
                          style: theme.textTheme.headlineMedium,
                        ),
                      ] else ...[
                        const SizedBox(height: 17),
                        TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'Поиск по имени и тексту',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Очистить поиск',
                                    icon: const Icon(Icons.close_rounded),
                                    onPressed: () => setState(_search.clear),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final item in const {
                              null: 'Все',
                              EntryKind.file: 'Файлы',
                              EntryKind.text: 'Тексты',
                            }.entries)
                              ChoiceChip(
                                label: Text(item.value),
                                selected: _filter == item.key,
                                onSelected: (_) =>
                                    setState(() => _filter = item.key),
                              ),
                            _sortMenu(),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (displayed.isEmpty)
                SliverToBoxAdapter(
                  child: PaperPanel(
                    padding: const EdgeInsets.all(24),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          history
                              ? Icons.search_off_rounded
                              : Icons.inbox_outlined,
                          color: theme.colorScheme.primary,
                          size: 29,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                history
                                    ? 'Записей нет'
                                    : 'Здесь появятся ваши передачи',
                                style: theme.textTheme.titleMedium,
                              ),
                              if (!history)
                                const Padding(
                                  padding: EdgeInsets.only(top: 3),
                                  child: Text(
                                    'Отправьте файл или сохраните первый текст.',
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (grid && !group)
                SliverGrid.builder(
                  itemCount: displayed.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: constraints.maxWidth >= 980 ? 3 : 2,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    mainAxisExtent: large ? 135 : 120,
                  ),
                  itemBuilder: (context, index) => card(displayed[index]),
                )
              else
                SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final child = card(row.entry);
                    return Padding(
                      key: ValueKey(row.entry.revision),
                      padding: EdgeInsets.only(bottom: compact ? 6 : 9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (row.day != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(3, 10, 3, 7),
                              child: Text(
                                row.day!,
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          if (!history && index >= recent)
                            TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0, end: 1),
                              duration: PaperMotion.of(context),
                              curve: Curves.easeOutCubic,
                              builder: (context, value, child) => Opacity(
                                opacity: value,
                                child: Align(heightFactor: value, child: child),
                              ),
                              child: child,
                            )
                          else
                            child,
                        ],
                      ),
                    );
                  },
                ),
              if (!history && entries.length > recent)
                SliverToBoxAdapter(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _expanded = !_expanded),
                      icon: AnimatedRotation(
                        turns: _expanded ? .5 : 0,
                        duration: PaperMotion.of(context),
                        child: const Icon(Icons.expand_more_rounded),
                      ),
                      label: Text(
                        _expanded ? 'Показать меньше' : 'Показать больше',
                      ),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        );
      },
    );
  }

  Widget _draftPanel() => PaperPanel(
    child: ExpansionTile(
      initiallyExpanded: _showDrafts,
      onExpansionChanged: (next) => _showDrafts = next,
      expansionAnimationStyle: AnimationStyle(
        duration: PaperMotion.of(context),
      ),
      leading: const Icon(Icons.edit_note_rounded),
      title: Text('Черновики на устройстве · ${bridge.drafts.length}'),
      children: [
        for (final draft in bridge.drafts)
          ListTile(
            title: Text(
              draft.name.trim().isEmpty ? 'Новый текст' : draft.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => widget.onDraft(draft),
            trailing: IconButton(
              tooltip: 'Удалить черновик',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final confirmed = await paperDialog<bool>(
                  context,
                  (context) => AlertDialog(
                    title: const Text('Удалить черновик?'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Отмена'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Удалить'),
                      ),
                    ],
                  ),
                );
                if (confirmed == true) {
                  try {
                    await bridge.discardDraft(draft.id);
                  } catch (error) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(errorLabel(error))),
                      );
                    }
                  }
                }
              },
            ),
          ),
      ],
    ),
  );

  static const _sorts = {
    'new': 'Сначала новые',
    'old': 'Сначала старые',
    'name': 'По названию',
    'size': 'По размеру',
  };

  Widget _sortMenu() => PopupMenuButton<String>(
    tooltip: 'Сортировка',
    initialValue: bridge.personal['sort'] as String? ?? 'new',
    popUpAnimationStyle: AnimationStyle(duration: PaperMotion.of(context)),
    onSelected: (value) async {
      try {
        await bridge.setPersonal('sort', value);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(errorLabel(error))));
        }
      }
    },
    itemBuilder: (context) => [
      for (final choice in _sorts.entries)
        PopupMenuItem(value: choice.key, child: Text(choice.value)),
    ],
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.swap_vert_rounded, size: 20),
          const SizedBox(width: 6),
          Text(_sorts[bridge.personal['sort']] ?? _sorts['new']!),
        ],
      ),
    ),
  );

  List<Entry> _entries() {
    if (!widget.history) return bridge.entries;
    final query = _search.text.trim().toLowerCase();
    final days = bridge.policy.historyDays;
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final result = bridge.entries
        .where(
          (item) =>
              (_filter == null || _filter == item.kind) &&
              (!bridge.policy.cleanup ||
                  days == 0 ||
                  item.modified.isAfter(cutoff)) &&
              (query.isEmpty ||
                  item.name.toLowerCase().contains(query) ||
                  (item.body?.toLowerCase().contains(query) ?? false)),
        )
        .toList();
    final sort = bridge.personal['sort'];
    if (sort != null && sort != 'new') {
      result.sort(
        (a, b) => switch (sort) {
          'old' => a.modified.compareTo(b.modified),
          'size' => b.size.compareTo(a.size),
          _ => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        },
      );
    }
    return result;
  }
}

class _LibraryActions extends StatelessWidget {
  const _LibraryActions(this.send, this.photo, this.text);
  final VoidCallback send, photo, text;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final wide = constraints.maxWidth >= 645;
      final sendButton = FilledButton.icon(
        style: FilledButton.styleFrom(
          minimumSize: Size(64, wide ? 90 : 57),
          alignment: wide ? AlignmentDirectional.centerStart : Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          textStyle: theme.textTheme.titleMedium,
        ),
        onPressed: send,
        icon: const Icon(Icons.upload_file_rounded, size: 25),
        label: const Text('Отправить файл'),
      );
      Widget action(VoidCallback onPressed, IconData icon, String label) =>
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: Size(64, wide ? 90 : 56),
              backgroundColor: PaperColors.of(context).panel,
              alignment: wide
                  ? AlignmentDirectional.centerStart
                  : Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              textStyle: theme.textTheme.titleMedium,
            ),
            onPressed: onPressed,
            icon: Icon(icon, size: 27),
            label: Text(label),
          );
      final photoButton = action(
        photo,
        Icons.add_photo_alternate_outlined,
        'Отправить фото',
      );
      final textButton = action(text, Icons.edit_note_rounded, 'Создать текст');
      return wide
          ? Row(
              children: [
                Expanded(child: sendButton),
                const SizedBox(width: 12),
                Expanded(child: photoButton),
                const SizedBox(width: 12),
                Expanded(child: textButton),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                sendButton,
                const SizedBox(height: 9),
                photoButton,
                const SizedBox(height: 9),
                textButton,
              ],
            );
    },
  );
}
