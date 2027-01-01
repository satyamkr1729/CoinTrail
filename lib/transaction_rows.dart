import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'workspace.dart';

sealed class TransactionListRow {
  const TransactionListRow();
}

class TransactionDayRow extends TransactionListRow {
  const TransactionDayRow(this.day, this.debitTotal);

  final DateTime day;
  final BigInt? debitTotal;
}

class TransactionCardRow extends TransactionListRow {
  const TransactionCardRow(this.transaction);

  final SavedTransaction transaction;
}

class TransactionRows extends StatelessWidget {
  const TransactionRows({
    super.key,
    required this.rows,
    required this.dayRowIndices,
    required this.headerBuilder,
    required this.cardBuilder,
  });

  final List<TransactionListRow> rows;
  final List<int> dayRowIndices;
  final Widget Function(BuildContext, TransactionDayRow) headerBuilder;
  final Widget Function(BuildContext, SavedTransaction) cardBuilder;

  @override
  Widget build(BuildContext context) => _TransactionRowsSliver(
    list: _TransactionRowsList(
      rows: rows,
      dayRowIndices: dayRowIndices,
      delegate: SliverChildBuilderDelegate((context, index) {
        return switch (rows[index]) {
          TransactionDayRow row => headerBuilder(context, row),
          TransactionCardRow(:final transaction) => Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              index == rows.length - 1 || rows[index + 1] is TransactionDayRow
                  ? 14
                  : 0,
            ),
            child: cardBuilder(context, transaction),
          ),
        };
      }, childCount: rows.length),
    ),
    overlay: LayoutBuilder(
      builder: (context, constraints) {
        final row = (constraints as _PinnedHeaderConstraints).row;
        return row == null
            ? const SizedBox.shrink()
            : headerBuilder(context, row);
      },
    ),
  );
}

class _PinnedHeaderConstraints extends BoxConstraints {
  const _PinnedHeaderConstraints(double width, this.row)
    : super.tightFor(width: width);

  final TransactionDayRow? row;

  @override
  bool operator ==(Object other) =>
      other is _PinnedHeaderConstraints && super == other && row == other.row;

  @override
  int get hashCode => Object.hash(super.hashCode, row);
}

class _TransactionRowsSliver extends MultiChildRenderObjectWidget {
  _TransactionRowsSliver({required Widget list, required Widget overlay})
    : super(children: [list, overlay]);

  @override
  _RenderTransactionRowsSliver createRenderObject(BuildContext context) =>
      _RenderTransactionRowsSliver();
}

class _RowsParentData extends ParentData
    with ContainerParentDataMixin<RenderObject> {}

/// The list provides scroll geometry and creates cards only near the viewport.
/// An overlay supplies the pinned header when its inline row is out of cache.
class _RenderTransactionRowsSliver extends RenderSliver
    with ContainerRenderObjectMixin<RenderObject, _RowsParentData> {
  double _pinnedTop = 0;
  double _pinnedHeight = 0;
  bool _showOverlay = false;

  _RenderTransactionRowsList get _list =>
      firstChild! as _RenderTransactionRowsList;
  RenderBox get _overlay => lastChild! as RenderBox;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! _RowsParentData) {
      child.parentData = _RowsParentData();
    }
  }

  @override
  void performLayout() {
    final list = _list;
    list.layout(constraints, parentUsesSize: true);
    geometry = list.geometry;
    final header = list.activeHeader;
    final overlayRow = header?.overlayRow;
    _overlay.layout(
      _PinnedHeaderConstraints(constraints.crossAxisExtent, overlayRow),
      parentUsesSize: true,
    );
    final pinnedHeight = header?.inlineHeight ?? _overlay.size.height;
    final room =
        (header?.sectionEnd ?? double.infinity) -
        constraints.scrollOffset -
        pinnedHeight;
    final pinnedTop = room < 0 ? room : 0.0;
    if (_pinnedTop != pinnedTop ||
        _pinnedHeight != pinnedHeight ||
        _showOverlay != (overlayRow != null)) {
      _pinnedTop = pinnedTop;
      _pinnedHeight = pinnedHeight;
      _showOverlay = overlayRow != null;
      markNeedsSemanticsUpdate();
    }
    list.setPinnedHeader(header?.inlineHeader, pinnedTop);
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    // The opaque pinned date covers cards passing under it.
    if (_pinnedHeight > 0 && mainAxisPosition < _pinnedTop + _pinnedHeight) {
      return true;
    }
    return _list.hitTest(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    context.paintChild(_list, offset);
    if (_showOverlay) {
      context.paintChild(_overlay, offset + Offset(0, _pinnedTop));
    }
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    if (child == _overlay) transform.translateByDouble(0, _pinnedTop, 0, 1);
  }

  @override
  double childScrollOffset(RenderObject child) =>
      child == _overlay ? constraints.scrollOffset + _pinnedTop : 0;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_showOverlay) visitor(_overlay);
    visitor(_list);
  }
}

class _TransactionRowsList extends SliverList {
  const _TransactionRowsList({
    required this.rows,
    required this.dayRowIndices,
    required super.delegate,
  });

  final List<TransactionListRow> rows;
  final List<int> dayRowIndices;

  @override
  SliverMultiBoxAdaptorElement createElement() =>
      _TransactionRowsListElement(this);

  @override
  _RenderTransactionRowsList createRenderObject(BuildContext context) =>
      _RenderTransactionRowsList(
        rows,
        dayRowIndices,
        childManager: context as SliverMultiBoxAdaptorElement,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTransactionRowsList renderObject,
  ) {
    renderObject.updateRows(rows, dayRowIndices);
  }
}

class _TransactionRowsListElement extends SliverMultiBoxAdaptorElement {
  _TransactionRowsListElement(super.widget) : super(replaceMovedChildren: true);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    // A pinned header can be onstage even when its original slot has scrolled away.
    final list = renderObject as _RenderTransactionRowsList;
    visitChildren((element) {
      final child = element.renderObject! as RenderBox;
      final data = child.parentData! as SliverMultiBoxAdaptorParentData;
      if (data.keptAlive || data.layoutOffset == null) return;
      final top = list.childMainAxisPosition(child);
      if (top < list.constraints.remainingPaintExtent &&
          top + child.paintBounds.height > 0) {
        visitor(element);
      }
    });
  }
}

typedef _ActiveHeader = ({
  RenderBox? inlineHeader,
  double? inlineHeight,
  TransactionDayRow? overlayRow,
  double sectionEnd,
});

class _RenderTransactionRowsList extends RenderSliverList {
  _RenderTransactionRowsList(
    this._rows,
    this._dayRowIndices, {
    required super.childManager,
  });

  List<TransactionListRow> _rows;
  List<int> _dayRowIndices;
  _ActiveHeader? activeHeader;
  RenderBox? _pinnedHeader;
  double _pinnedTop = 0;
  bool _paintingRows = false;

  void updateRows(List<TransactionListRow> rows, List<int> dayRowIndices) {
    if (identical(_rows, rows) && identical(_dayRowIndices, dayRowIndices)) {
      return;
    }
    _rows = rows;
    _dayRowIndices = dayRowIndices;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    activeHeader = _findActiveHeader();
  }

  _ActiveHeader? _findActiveHeader() {
    final scrollOffset = constraints.scrollOffset;
    if (!geometry!.visible || scrollOffset <= 0) return null;

    var firstVisible = firstChild;
    while (firstVisible != null &&
        childScrollOffset(firstVisible)! + paintExtentOf(firstVisible) <=
            scrollOffset) {
      firstVisible = childAfter(firstVisible);
    }
    if (firstVisible == null) return null;

    final dayIndex = _dayIndexFor(indexOf(firstVisible));
    final headerIndex = _dayRowIndices[dayIndex];
    RenderBox? inlineHeader = firstVisible;
    while (inlineHeader != null && indexOf(inlineHeader) > headerIndex) {
      inlineHeader = childBefore(inlineHeader);
    }
    if (inlineHeader != null &&
        childScrollOffset(inlineHeader)! >= scrollOffset) {
      // The section header is still at its normal position.
      return null;
    }

    var sectionEnd = geometry!.scrollExtent;
    if (dayIndex + 1 < _dayRowIndices.length) {
      final nextHeader = _dayRowIndices[dayIndex + 1];
      var next = childAfter(firstVisible);
      while (next != null && indexOf(next) < nextHeader) {
        next = childAfter(next);
      }
      sectionEnd = next == null ? double.infinity : childScrollOffset(next)!;
    }
    return (
      inlineHeader: inlineHeader,
      inlineHeight: inlineHeader == null ? null : paintExtentOf(inlineHeader),
      overlayRow: inlineHeader == null
          ? _rows[headerIndex] as TransactionDayRow
          : null,
      sectionEnd: sectionEnd,
    );
  }

  int _dayIndexFor(int firstIndex) {
    var start = 0;
    var end = _dayRowIndices.length;
    while (start + 1 < end) {
      final mid = (start + end) ~/ 2;
      if (_dayRowIndices[mid] <= firstIndex) {
        start = mid;
      } else {
        end = mid;
      }
    }
    return start;
  }

  void setPinnedHeader(RenderBox? header, double top) {
    if (_pinnedHeader == header && _pinnedTop == top) return;
    _pinnedHeader = header;
    _pinnedTop = top;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  double childMainAxisPosition(RenderBox child) => child == _pinnedHeader
      ? (_paintingRows ? -child.size.height : _pinnedTop)
      : super.childMainAxisPosition(child);

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintingRows = true;
    super.paint(context, offset);
    _paintingRows = false;
    if (_pinnedHeader case final header?) {
      context.paintChild(header, offset + Offset(0, _pinnedTop));
    }
  }
}
