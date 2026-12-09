// SPDX-FileCopyrightText: 2019-2021 Vishesh Handa <me@vhanda.in>
//
// SPDX-License-Identifier: AGPL-3.0-or-later
// TAG: AppFlowy Editor Support v2
// Features: WYSIWYG editing, Tables, Bullet/Numbered lists, Checkboxes, Headings
// Build: 61
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gitjournal/core/folder/notes_folder.dart';
import 'package:gitjournal/core/note.dart';
import 'package:gitjournal/core/notes/note.dart';
import 'package:gitjournal/editors/common.dart' as gj;
import 'package:gitjournal/editors/utils/disposable_change_notifier.dart';
import 'package:appflowy_editor/appflowy_editor.dart';

// --- Markdown serialization: force space indentation ------------------------
//
// AppFlowy's [DocumentMarkdownEncoder] hard-codes a leading TAB (`'\t'`) for
// every nested block (see `convertNodes(..., withIndent: true)`). That makes
// the WYSIWYG editor rewrite a note's indentation (spaces -> tabs) as soon as
// a single character is edited. The parsers below override the five block
// types that emit nested indentation and prefix their children with spaces
// instead, using [_kMarkdownIndentWidth] spaces per level. Code-block content
// is left untouched because the prefix is only applied to the outer child
// output, never to the delta text inside a block.

/// Number of spaces used for one level of nested indentation.
const int _kMarkdownIndentWidth = 2;

/// Prepends [width] spaces to every non-empty line of [text].
///
/// Mirrors [DocumentMarkdownEncoder.convertNodes] with `withIndent: true`, but
/// uses spaces instead of a tab. Returns `null` when [text] is `null` so that
/// callers can keep distinguishing "no encoder" from "encoder present but no
/// children" (the default parsers rely on that distinction for empty blocks).
/// Empty lines are left blank so paragraph spacing inside nested blocks is
/// preserved.
String? _indentWithSpaces(String? text, int width) {
  if (text == null) return null;
  if (text.isEmpty) return '';
  final prefix = ' ' * width;
  return text
      .split('\n')
      .map((line) => line.isEmpty ? line : '$prefix$line')
      .join('\n');
}

/// Custom parsers that override AppFlowy's defaults to emit space indentation.
///
/// `documentToMarkdown` places `customParsers` *before* its built-in parsers
/// and selects the first match by id, so these replace the tab-indenting
/// defaults while every other block type (code, heading, image, table,
/// divider) keeps the stock behavior.
const List<NodeParser> _kSpaceIndentParsers = [
  _SpaceBulletedListNodeParser(),
  _SpaceNumberedListNodeParser(),
  _SpaceTodoListNodeParser(),
  _SpaceParagraphNodeParser(),
  _SpaceQuoteNodeParser(),
];

/// Encodes [document] to Markdown using space indentation for nested blocks.
///
/// Used both when loading (to compute the baseline for the "unchanged" check)
/// and when saving, so the two always agree and an untouched note is never
/// rewritten just because the encoding style changed.
String _encodeDocument(Document document) =>
    documentToMarkdown(document, customParsers: _kSpaceIndentParsers);

class _SpaceBulletedListNodeParser extends NodeParser {
  const _SpaceBulletedListNodeParser();

  @override
  String get id => BulletedListBlockKeys.type;

  @override
  String transform(Node node, DocumentMarkdownEncoder? encoder) {
    final delta = node.delta ?? Delta()..insert('');
    final children = _indentWithSpaces(
      encoder?.convertNodes(node.children),
      _kMarkdownIndentWidth,
    );
    var markdown = '* ${DeltaMarkdownEncoder().convert(delta)}\n';
    if (children != null && children.isNotEmpty) {
      markdown += children;
    }
    return markdown;
  }
}

class _SpaceNumberedListNodeParser extends NodeParser {
  const _SpaceNumberedListNodeParser();

  @override
  String get id => NumberedListBlockKeys.type;

  @override
  String transform(Node node, DocumentMarkdownEncoder? encoder) {
    final delta = node.delta ?? Delta()..insert('');
    final number = node.attributes[NumberedListBlockKeys.number] ?? '1';
    final children = _indentWithSpaces(
      encoder?.convertNodes(node.children),
      _kMarkdownIndentWidth,
    );
    var markdown = '$number. ${DeltaMarkdownEncoder().convert(delta)}\n';
    if (children != null && children.isNotEmpty) {
      markdown += children;
    }
    return markdown;
  }
}

class _SpaceTodoListNodeParser extends NodeParser {
  const _SpaceTodoListNodeParser();

  @override
  String get id => TodoListBlockKeys.type;

  @override
  String transform(Node node, DocumentMarkdownEncoder? encoder) {
    final delta = node.delta ?? Delta()..insert('');
    final checked =
        node.attributes[TodoListBlockKeys.checked] == true ? '- [x]' : '- [ ]';
    final children = _indentWithSpaces(
      encoder?.convertNodes(node.children),
      _kMarkdownIndentWidth,
    );
    var markdown = '$checked ${DeltaMarkdownEncoder().convert(delta)}\n';
    if (children != null && children.isNotEmpty) {
      markdown += children;
    }
    return markdown;
  }
}

class _SpaceParagraphNodeParser extends NodeParser {
  const _SpaceParagraphNodeParser();

  @override
  String get id => ParagraphBlockKeys.type;

  @override
  String transform(Node node, DocumentMarkdownEncoder? encoder) {
    final delta = node.delta ?? Delta()..insert('');
    final children = _indentWithSpaces(
      encoder?.convertNodes(node.children),
      _kMarkdownIndentWidth,
    );
    var markdown = DeltaMarkdownEncoder().convert(delta);
    if (markdown.isEmpty && children == null) {
      return '';
    } else if (node
            .findParent((element) => element.type == TableBlockKeys.type) ==
        null) {
      markdown += '\n';
    }
    if (children != null && children.isNotEmpty) {
      markdown += children;
    }
    return markdown;
  }
}

class _SpaceQuoteNodeParser extends NodeParser {
  const _SpaceQuoteNodeParser();

  @override
  String get id => QuoteBlockKeys.type;

  @override
  String transform(Node node, DocumentMarkdownEncoder? encoder) {
    final delta = node.delta ?? Delta()..insert('');
    final children = _indentWithSpaces(
      encoder?.convertNodes(node.children),
      _kMarkdownIndentWidth,
    );
    var markdown = '> ${DeltaMarkdownEncoder().convert(delta)}\n';
    if (children != null && children.isNotEmpty) {
      markdown += children;
    }
    return markdown;
  }
}

/// A standalone WYSIWYG Markdown Editor using AppFlowy Editor
class AppFlowyNoteEditor extends StatefulWidget implements gj.Editor {
  final Note note;
  final NotesFolder parentFolder;
  final bool noteModified;
  @override
  final gj.EditorCommon common;
  final bool editMode;
  final String? highlightString;
  final ThemeData theme;

  const AppFlowyNoteEditor({
    super.key,
    required this.note,
    required this.parentFolder,
    required this.noteModified,
    required this.editMode,
    required this.highlightString,
    required this.theme,
    required this.common,
  });

  @override
  AppFlowyNoteEditorState createState() => AppFlowyNoteEditorState();
}

class AppFlowyNoteEditorState extends State<AppFlowyNoteEditor>
    with DisposableChangeNotifier
    implements gj.EditorState {
  late EditorState _editorState;
  late TextEditingController _titleController;
  bool _isModified = false;
  late Note _note;
  StreamSubscription? _transactionSub;
  String _originalMarkdown = '';  // 保存原始 Markdown，用于未修改时恢复
  String _initialEditorContent = '';  // 保存初始编辑器内容（Markdown 格式），用于检测是否真正修改
  VoidCallback? _selectionListener;
  bool _isInTable = false;

  @override
  void initState() {
    super.initState();
    _isModified = widget.noteModified;
    _titleController = TextEditingController(text: widget.note.title ?? '');
    _loadNote(widget.note);
  }

  /// (Re)initialise the editor state for [note] and (re)wire the listeners.
  ///
  /// The transaction listener marks the note as modified, while the selection
  /// listener keeps the table toolbar in sync. Both must be rebound whenever
  /// the underlying [EditorState] is replaced (e.g. when switching notes).
  void _loadNote(Note note) {
    _note = note;
    _originalMarkdown = note.body;
    _titleController.text = note.title ?? '';

    final document = markdownToDocument(note.body);
    _editorState = EditorState(document: document);
    _initialEditorContent = _encodeDocument(_editorState.document);

    _subscribeToEditor();
  }

  void _subscribeToEditor() {
    _transactionSub?.cancel();
    if (_selectionListener != null) {
      // Safe even if the listener was never added to the current notifier.
      _editorState.selectionNotifier.removeListener(_selectionListener!);
    }

    _transactionSub = _editorState.transactionStream.listen((_) {
      if (!_isModified) {
        setState(() {
          _isModified = true;
        });
        notifyListeners();
      }
    });

    _selectionListener = () => _updateTableState();
    _editorState.selectionNotifier.addListener(_selectionListener!);
  }

  void _updateTableState() {
    if (!mounted) return;
    
    final wasInTable = _isInTable;
    _isInTable = _isSelectionInTable();
    
    if (wasInTable != _isInTable) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _transactionSub?.cancel();
    if (_selectionListener != null) {
      _editorState.selectionNotifier.removeListener(_selectionListener!);
    }
    _titleController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(AppFlowyNoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noteModified != widget.noteModified) {
      _isModified = widget.noteModified;
    }
    if (oldWidget.note != widget.note) {
      // Drop listeners bound to the old EditorState before replacing it.
      _transactionSub?.cancel();
      if (_selectionListener != null) {
        _editorState.selectionNotifier.removeListener(_selectionListener!);
      }
      _selectionListener = null;
      _loadNote(widget.note);
    }
  }

  /// Check if current selection is inside a table
  bool _isSelectionInTable() => _findTableCellNode() != null;

  /// Walk up from the selection to the surrounding table node.
  Node? _findTableNode() {
    final cell = _findTableCellNode();
    final table = cell?.parent;
    return table != null && table.type == TableBlockKeys.type ? table : null;
  }

  /// Walk up from the selection to the surrounding table cell node.
  ///
  /// The selection path inside a table is `[tableIndex, cellIndex, childIndex]`,
  /// so the row/column must be read from the cell's attributes instead of being
  /// derived from the path: children are stored column-major, which means the
  /// middle index is neither the row nor the column.
  Node? _findTableCellNode() {
    final sel = _editorState.selection;
    if (sel == null) return null;
    Node? node = _editorState.getNodeAtPath(sel.start.path);
    while (node != null) {
      if (node.type == TableCellBlockKeys.type) {
        return node;
      }
      node = node.parent;
    }
    return null;
  }

  /// Get the (row, column) of the cell the selection is in.
  ///
  /// Returns `MapEntry(row, col)`. Reads from the cell's attributes because the
  /// path cannot be used to derive the position (see [_findTableCellNode]).
  MapEntry<int, int>? _getTableCellPosition() {
    final cell = _findTableCellNode();
    if (cell == null) return null;
    final row = cell.attributes[TableCellBlockKeys.rowPosition] as int?;
    final col = cell.attributes[TableCellBlockKeys.colPosition] as int?;
    if (row == null || col == null) return null;
    return MapEntry(row, col);
  }

  @override
  Note getNote() {
    final currentContent = _encodeDocument(_editorState.document);
    
    // 比较当前内容和初始内容，判断是否真正修改过
    // 这样可以处理编辑后又撤销的情况
    if (currentContent == _initialEditorContent) {
      // 内容未改变，返回原始 Markdown（避免被规范化）
      return _note.copyWith(
        body: _originalMarkdown,
        title: _titleController.text.trim(),
        type: NoteType.Unknown,
      );
    }
    
    // 内容真正改变了，返回编辑器内容
    return _note.copyWith(
      body: currentContent,
      title: _titleController.text.trim(),
      type: NoteType.Unknown,
    );
  }

  @override
  Future<void> addImage(String filePath) async {
    // TODO: Implement image insertion
  }

  @override
  bool get noteModified => _isModified;

  @override
  gj.SearchInfo search(String? text) {
    // TODO: Implement search
    return gj.SearchInfo();
  }

  @override
  void scrollToResult(String text, int num) {
    // TODO: Implement scroll to result
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return gj.EditorScaffold(
      startingNote: widget.note,
      editor: widget,
      editorState: this,
      noteModified: _isModified,
      editMode: widget.editMode,
      parentFolder: _note.parent,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                hintText: 'Title',
                border: InputBorder.none,
              ),
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
              onChanged: (_) {
                _isModified = true;
                notifyListeners();
              },
            ),
          ),
          const Divider(height: 1),
          _buildToolbar(colorScheme),
          const Divider(height: 1),
          Expanded(
            child: _buildEditor(colorScheme),
          ),
        ],
      ),
      onUndoSelected: () {},
      onRedoSelected: () {},
      undoAllowed: false,
      redoAllowed: false,
      findAllowed: false,
    );
  }

  Widget _buildEditor(ColorScheme colorScheme) {
    return AppFlowyEditor(
      editorState: _editorState,
      editable: true,
      autoFocus: true,
      showMagnifier: false,
      editorStyle: EditorStyle.mobile(
        padding: const EdgeInsets.all(16),
        cursorColor: colorScheme.primary,
        selectionColor: colorScheme.primaryContainer.withValues(alpha: 0.4),
        textStyleConfiguration: TextStyleConfiguration(
          text: TextStyle(
            color: colorScheme.onSurface,
            fontSize: 16,
            height: 1.5,
          ),
          bold: TextStyle(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
          italic: TextStyle(
            color: colorScheme.onSurface,
            fontStyle: FontStyle.italic,
          ),
          underline: TextStyle(
            color: colorScheme.onSurface,
            decoration: TextDecoration.underline,
          ),
          strikethrough: TextStyle(
            color: colorScheme.onSurface,
            decoration: TextDecoration.lineThrough,
          ),
          code: TextStyle(
            color: colorScheme.primary,
            backgroundColor: colorScheme.primaryContainer.withValues(alpha: 0.3),
            fontFamily: 'monospace',
            fontSize: 14,
          ),
        ),
      ),
      blockComponentBuilders: standardBlockComponentBuilderMap,
      characterShortcutEvents: standardCharacterShortcutEvents,
      commandShortcutEvents: standardCommandShortcutEvents,
    );
  }

  Widget _buildToolbar(ColorScheme colorScheme) {
    return Material(
      color: colorScheme.surfaceContainerLow,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: _isInTable
                ? _buildTableToolbar(colorScheme)
                : _buildNormalToolbar(colorScheme),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildNormalToolbar(ColorScheme colorScheme) {
    return [
      _buildToolbarButton(
        icon: Icons.title,
        tooltip: 'Heading H1',
        onPressed: () => _toggleHeading(1),
      ),
      _buildToolbarButton(
        icon: Icons.format_size,
        tooltip: 'Heading H2',
        onPressed: () => _toggleHeading(2),
      ),
      _buildToolbarButton(
        icon: Icons.format_size,
        tooltip: 'Heading H3',
        onPressed: () => _toggleHeading(3),
        iconSize: 18,
      ),
      _buildDivider(colorScheme),
      _buildToolbarButton(
        icon: Icons.format_bold,
        tooltip: 'Bold',
        onPressed: () => _editorState.toggleAttribute(BuiltInAttributeKey.bold),
      ),
      _buildToolbarButton(
        icon: Icons.format_italic,
        tooltip: 'Italic',
        onPressed: () => _editorState.toggleAttribute(BuiltInAttributeKey.italic),
      ),
      _buildToolbarButton(
        icon: Icons.format_underlined,
        tooltip: 'Underline',
        onPressed: () => _editorState.toggleAttribute(BuiltInAttributeKey.underline),
      ),
      _buildToolbarButton(
        icon: Icons.strikethrough_s,
        tooltip: 'Strikethrough',
        onPressed: () => _editorState.toggleAttribute(BuiltInAttributeKey.strikethrough),
      ),
      _buildDivider(colorScheme),
      _buildToolbarButton(
        icon: Icons.format_list_bulleted,
        tooltip: 'Bullet List',
        onPressed: () => _toggleBlockType(BulletedListBlockKeys.type),
      ),
      _buildToolbarButton(
        icon: Icons.format_list_numbered,
        tooltip: 'Numbered List',
        onPressed: () => _toggleBlockType(NumberedListBlockKeys.type),
      ),
      _buildToolbarButton(
        icon: Icons.check_box_outlined,
        tooltip: 'Todo List',
        onPressed: () => _toggleTodoList(),
      ),
      _buildDivider(colorScheme),
      _buildToolbarButton(
        icon: Icons.format_quote,
        tooltip: 'Quote',
        onPressed: () => _toggleBlockType(QuoteBlockKeys.type),
      ),
      _buildToolbarButton(
        icon: Icons.table_chart,
        tooltip: 'Insert Table',
        onPressed: _showInsertTableDialog,
      ),
    ];
  }

  List<Widget> _buildTableToolbar(ColorScheme colorScheme) {
    return [
      _buildTableToolbarButton(
        icon: Icons.table_rows,
        badge: Icons.add,
        badgeAlignment: Alignment.bottomRight,
        tooltip: 'Table: Add Row Below',
        onPressed: _tableAddRow,
      ),
      _buildTableToolbarButton(
        icon: Icons.table_rows,
        badge: Icons.add,
        badgeAlignment: Alignment.topRight,
        tooltip: 'Table: Add Row Above',
        onPressed: _tableAddRowAbove,
      ),
      _buildTableToolbarButton(
        icon: Icons.view_column,
        badge: Icons.add,
        badgeAlignment: Alignment.centerRight,
        tooltip: 'Table: Add Column Right',
        onPressed: _tableAddColumn,
      ),
      _buildDivider(colorScheme),
      _buildTableToolbarButton(
        icon: Icons.table_rows,
        badge: Icons.remove,
        badgeAlignment: Alignment.bottomRight,
        badgeColor: colorScheme.error,
        tooltip: 'Table: Delete Row',
        onPressed: _tableDeleteRow,
      ),
      _buildTableToolbarButton(
        icon: Icons.view_column,
        badge: Icons.remove,
        badgeAlignment: Alignment.centerRight,
        badgeColor: colorScheme.error,
        tooltip: 'Table: Delete Column',
        onPressed: _tableDeleteColumn,
      ),
      _buildDivider(colorScheme),
      _buildToolbarButton(
        icon: Icons.content_copy,
        tooltip: 'Table: Duplicate Row',
        onPressed: _tableDuplicateRow,
      ),
    ];
  }

  /// Builds a toolbar button whose small +/- badge shows whether a row or a
  /// column is affected, and where it is inserted.
  Widget _buildTableToolbarButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    IconData? badge,
    Alignment badgeAlignment = Alignment.bottomRight,
    Color? badgeColor,
  }) {
    final theme = Theme.of(context);
    final iconColor = theme.iconTheme.color ?? theme.colorScheme.onSurface;

    Widget iconWidget = Icon(icon, size: 22, color: iconColor);
    if (badge != null) {
      iconWidget = SizedBox(
        width: 26,
        height: 26,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Center(child: Icon(icon, size: 22, color: iconColor)),
            Align(
              alignment: badgeAlignment,
              child: Container(
                padding: const EdgeInsets.all(1),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  badge,
                  size: 12,
                  color: badgeColor ?? iconColor,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return IconButton(
      icon: iconWidget,
      tooltip: tooltip,
      onPressed: onPressed,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  Widget _buildToolbarButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    double iconSize = 20,
  }) {
    return IconButton(
      icon: Icon(icon, size: iconSize),
      tooltip: tooltip,
      onPressed: onPressed,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  Widget _buildDivider(ColorScheme colorScheme) {
    return Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color: colorScheme.outlineVariant.withValues(alpha: 0.5),
    );
  }

  /// Toggle block type using formatNode
  void _toggleBlockType(String targetType) {
    final selection = _editorState.selection;
    if (selection == null) {
      debugPrint('No selection available');
      return;
    }
    final node = _editorState.getNodeAtPath(selection.start.path);
    if (node == null) {
      debugPrint('No node at selection');
      return;
    }
    final newType = node.type == targetType ? ParagraphBlockKeys.type : targetType;
    debugPrint('Toggling block: ${node.type} -> $newType at path ${selection.start.path}');
    _editorState.formatNode(
      selection,
      (node) => node.copyWith(type: newType),
    );
  }

  /// Toggle todo list with checked attribute
  void _toggleTodoList() {
    final selection = _editorState.selection;
    if (selection == null) {
      debugPrint('No selection available');
      return;
    }
    final node = _editorState.getNodeAtPath(selection.start.path);
    if (node == null) {
      debugPrint('No node at selection');
      return;
    }
    final isTodo = node.type == TodoListBlockKeys.type;
    final newType = isTodo ? ParagraphBlockKeys.type : TodoListBlockKeys.type;
    debugPrint('Toggling todo: ${node.type} -> $newType');
    if (isTodo) {
      _editorState.formatNode(
        selection,
        (node) => node.copyWith(type: newType),
      );
    } else {
      _editorState.formatNode(
        selection,
        (node) => node.copyWith(
          type: newType,
          attributes: {
            ...node.attributes,
            TodoListBlockKeys.checked: false,
          },
        ),
      );
    }
  }

  /// Toggle heading level
  void _toggleHeading(int level) {
    final selection = _editorState.selection;
    if (selection == null) {
      debugPrint('No selection available');
      return;
    }
    final node = _editorState.getNodeAtPath(selection.start.path);
    if (node == null) {
      debugPrint('No node at selection');
      return;
    }
    final isHeading = node.type == HeadingBlockKeys.type;
    final currentLevel = node.attributes[HeadingBlockKeys.level] ?? 1;
    final shouldToggleOff = isHeading && currentLevel == level;
    final newType = shouldToggleOff ? ParagraphBlockKeys.type : HeadingBlockKeys.type;
    final newAttributes = shouldToggleOff
        ? <String, dynamic>{}
        : {...node.attributes, HeadingBlockKeys.level: level};
    debugPrint('Toggling heading: ${node.type} -> $newType level $level');
    _editorState.formatNode(
      selection,
      (node) => node.copyWith(
        type: newType,
        attributes: newAttributes,
      ),
    );
  }

  // --- Table Operations ---
  void _showInsertTableDialog() {
    showDialog(
      context: context,
      builder: (context) => _InsertTableDialog(
        onInsert: _insertTable,
      ),
    );
  }

  void _insertTable(int rows, int cols) {
    final children = _editorState.document.root.children;
    final sel = _editorState.selection;

    // Normalise to a top-level path so we never insert *inside* an existing
    // block (e.g. inside a table cell or a list item).
    Path insertPath;
    Node? currentNode;
    if (sel != null && sel.end.path.isNotEmpty) {
      final index = sel.end.path.first;
      currentNode = _editorState.getNodeAtPath([index]);
      insertPath = [index];
    } else {
      insertPath = [children.length];
    }

    // TableNode.fromList expects the outer list to be columns and the inner list
    // to be rows (column-major storage).
    final tableData = List.generate(
      cols,
      (_) => List.generate(rows, (_) => ''),
    );
    final tableNode = TableNode.fromList(tableData);
    final transaction = _editorState.transaction;

    Path tablePath;
    if (currentNode != null &&
        currentNode.delta != null &&
        currentNode.delta!.isEmpty) {
      // Replace the empty paragraph in place.
      transaction
        ..insertNode(insertPath, tableNode.node)
        ..deleteNode(currentNode);
      tablePath = insertPath;
    } else {
      transaction.insertNode(insertPath.next, tableNode.node);
      tablePath = insertPath.next;
    }
    // [tablePath, 0, 0] -> first cell's text node.
    transaction.afterSelection = Selection.collapsed(
      Position(path: tablePath + [0, 0], offset: 0),
    );
    _editorState.apply(transaction);
    debugPrint('Inserted table ${rows}x$cols');
  }

  /// AppFlowy stores table cells column-major and requires every (col, row)
  /// pair to exist exactly once, with `children.length == colsLen * rowsLen`.
  /// When that invariant is broken the table silently stops rendering, so we
  /// repair the cell positions before every operation. If the cell count does
  /// not match the declared dimensions the table is left untouched to avoid
  /// losing data.
  ///
  /// The positions are attribute driven, so the physical order of the cells is
  /// irrelevant. Older versions inserted cells row-major, therefore rewriting
  /// the attributes from the physical index would silently scramble those
  /// tables and a row deletion would hit a different row. Only repair the
  /// attributes when they are missing, out of range or duplicated.
  void _normalizeTable(Node tableNode) {
    final colsLen = tableNode.attributes[TableBlockKeys.colsLen] as int? ?? 0;
    final rowsLen = tableNode.attributes[TableBlockKeys.rowsLen] as int? ?? 0;
    if (colsLen <= 0 || rowsLen <= 0) return;
    final cells = tableNode.children.toList();
    if (cells.length != colsLen * rowsLen) {
      debugPrint(
        'Table ${tableNode.path} is corrupted: ${cells.length} cells, '
        'expected ${colsLen * rowsLen}',
      );
      return;
    }

    final seen = <int>{};
    for (final cell in cells) {
      final col = cell.attributes[TableCellBlockKeys.colPosition] as int?;
      final row = cell.attributes[TableCellBlockKeys.rowPosition] as int?;
      if (col == null || row == null) break;
      if (col < 0 || col >= colsLen || row < 0 || row >= rowsLen) break;
      if (!seen.add(col * rowsLen + row)) break;
    }
    if (seen.length == cells.length) return;

    final transaction = _editorState.transaction;
    for (var col = 0; col < colsLen; col++) {
      for (var row = 0; row < rowsLen; row++) {
        final cell = cells[col * rowsLen + row];
        if (cell.attributes[TableCellBlockKeys.colPosition] != col ||
            cell.attributes[TableCellBlockKeys.rowPosition] != row) {
          transaction.updateNode(cell, {
            TableCellBlockKeys.colPosition: col,
            TableCellBlockKeys.rowPosition: row,
          });
        }
      }
    }
    if (transaction.operations.isNotEmpty) {
      transaction.afterSelection = transaction.beforeSelection;
      _editorState.apply(transaction);
    }
  }

  void _tableAddRow() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    // Insert a new row *below* the current one.
    TableActions.add(
      tableNode,
      cellPos.key + 1,
      _editorState,
      TableDirection.row,
    );
  }

  void _tableAddRowAbove() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    // Insert a new row *above* the current one.
    TableActions.add(tableNode, cellPos.key, _editorState, TableDirection.row);
  }

  void _tableAddColumn() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    // Insert a new column to the *right* of the current one.
    TableActions.add(
      tableNode,
      cellPos.value + 1,
      _editorState,
      TableDirection.col,
    );
  }

  void _tableDeleteRow() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    final rowsLen = tableNode.attributes[TableBlockKeys.rowsLen] as int? ?? 0;
    if (rowsLen <= 1) return; // keep at least one row
    TableActions.delete(
      tableNode,
      cellPos.key,
      _editorState,
      TableDirection.row,
    );
  }

  void _tableDeleteColumn() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    final colsLen = tableNode.attributes[TableBlockKeys.colsLen] as int? ?? 0;
    if (colsLen <= 1) return; // keep at least one column
    TableActions.delete(
      tableNode,
      cellPos.value,
      _editorState,
      TableDirection.col,
    );
  }

  void _tableDuplicateRow() {
    final tableNode = _findTableNode();
    if (tableNode == null) return;
    _normalizeTable(tableNode);
    final cellPos = _getTableCellPosition();
    if (cellPos == null) return;
    TableActions.duplicate(
      tableNode,
      cellPos.key,
      _editorState,
      TableDirection.row,
    );
  }
}


// --- Insert Table Dialog ---
class _InsertTableDialog extends StatefulWidget {
  final Function(int rows, int cols) onInsert;

  const _InsertTableDialog({required this.onInsert});

  @override
  _InsertTableDialogState createState() => _InsertTableDialogState();
}

class _InsertTableDialogState extends State<_InsertTableDialog> {
  int _rows = 3;
  int _cols = 3;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Insert Table'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Text('Rows:'),
              Expanded(
                child: Slider(
                  value: _rows.toDouble(),
                  min: 1,
                  max: 10,
                  divisions: 9,
                  label: _rows.toString(),
                  onChanged: (value) {
                    setState(() {
                      _rows = value.toInt();
                    });
                  },
                ),
              ),
              Text(_rows.toString()),
            ],
          ),
          Row(
            children: [
              const Text('Columns:'),
              Expanded(
                child: Slider(
                  value: _cols.toDouble(),
                  min: 1,
                  max: 10,
                  divisions: 9,
                  label: _cols.toString(),
                  onChanged: (value) {
                    setState(() {
                      _cols = value.toInt();
                    });
                  },
                ),
              ),
              Text(_cols.toString()),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () {
            widget.onInsert(_rows, _cols);
            Navigator.pop(context);
          },
          child: const Text('Insert'),
        ),
      ],
    );
  }
}
