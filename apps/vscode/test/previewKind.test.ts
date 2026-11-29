import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DEFAULT_PREVIEW_CHOICES, previewChoices, previewKindOf, previewLabels } from '../src/history/previewKind.ts';

test('previewable files are Markdown, SVG and .xml (VectorDrawable candidates)', () => {
  assert.equal(previewKindOf('README.md'), 'markdown');
  assert.equal(previewKindOf('docs/a.MARKDOWN'), 'markdown');
  assert.equal(previewKindOf('notes.mkdn'), 'markdown');
  assert.equal(previewKindOf('icon.svg'), 'svg');
  assert.equal(previewKindOf('res/drawable/icon.xml'), 'drawable');
  assert.equal(previewKindOf('logo.png'), undefined);
  assert.equal(previewKindOf('main.rs'), undefined);
  // とびとびに選んだコミットの差分では、名前に短い ID が付く
  assert.equal(previewKindOf('README.md — 1a2b3c4d'), 'markdown');
  assert.equal(previewKindOf('icon.svg — 1a2b3c4d'), 'svg');
});

test('the remembered choices default to the preview and drop values a kind does not have', () => {
  assert.deepEqual(previewChoices(undefined), DEFAULT_PREVIEW_CHOICES);
  assert.deepEqual(previewChoices({ markdown: 'text', svg: 'mobile', drawable: 'mobile' }), {
    markdown: 'text',
    svg: 'mobile',
    drawable: 'picture',
  });
  assert.deepEqual(previewChoices({ markdown: 'picture', svg: 3 }), DEFAULT_PREVIEW_CHOICES);
});

test('the switch says Diff for a changed file and Text for an unchanged one', () => {
  assert.deepEqual(
    previewLabels('svg', true).map((l) => [l.choice, l.label]),
    [
      ['text', 'Diff'],
      ['picture', 'Picture'],
      ['mobile', 'Mobile'],
    ],
  );
  assert.deepEqual(
    previewLabels('markdown', false).map((l) => l.label),
    ['Text', 'Preview'],
  );
  assert.deepEqual(
    previewLabels('drawable', true).map((l) => l.label),
    ['Diff', 'Picture'],
  );
});
