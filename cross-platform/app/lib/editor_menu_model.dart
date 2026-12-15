/// Menu order is independent of widget layout and keeps the engine ordinals.
enum EditorAdjustmentGroup {
  light('光线', [1, 2, 3, 4, 5, 6, 0, -5]),
  color('色彩', [7, 8, 10, 9, -6, -2]),
  detail('质感', [11, 12, 13, 14, -7, 15, 16]),
  local('局部', [-8, -10, -11, -12]);

  const EditorAdjustmentGroup(this.label, this.items);
  final String label;
  final List<int> items;
}

const editorMenuSpecialLabels = {
  -5: '曲线',
  -6: 'HSL',
  -2: '调色盘',
  -7: '去灰',
  -8: '画笔',
  -10: '线性渐变',
  -11: '径向渐变',
  -12: '主体',
};

const editorPortraitMenuEntries = [
  (3, '自然精修', 'natural'),
  (5, 'AI 精修', 'portrait-ai'),
  (1, '皮肤', 'skin'),
  (0, '面部', 'face'),
  (2, '塑形', 'body'),
  (4, '修补', 'heal'),
];
