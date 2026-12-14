// The note HTML corpus for the iOS editor, written by the web code.
//
//   node scripts/note-html-corpus.mjs           writes the file
//   node scripts/note-html-corpus.mjs --check   fails if the committed file is stale
//
// Each case is a hand-written input run through the web's own pipeline
// (src/test/noteHtmlPipeline.ts): headless Tiptap with the editor's schema extensions,
// getHTML(), then validateNoteContentLength and sanitizeHtml, as encryptedNotes.ts runs
// them before encrypting. The result is the stored form: what a note body looks like
// after decryption. The Swift corpus gate (NoteHTMLCorpusTests.swift) round-trips every
// case byte for byte and checks the verdict in `expect`. The plan's contract is
// "167 · Native editor, v1 subset" in docs/plans/2026-12-11-ios-swiftui-app-plan.md.
//
// Every case is synthetic. Never put real note content here.
//
// `source` says how the stored form was made:
//   editor    loaded in the editor and saved. Also records the form after the first
//             transaction, which is what the web autosaves (TrailingNode).
//   import    the sanitizer alone, as an import stores a note without the editor.
//   verbatim  the input as written. The web cannot store these: the script checks that
//             the sanitizer would change each one. They test that the iOS gate refuses
//             HTML that is not the stored form, and never repairs it.
//
// `expect` is "editable", or the reason the iOS gate gives for opening the note
// read-only (`ReadOnlyReason` in ios/YidhanCore/Sources/YidhanCore/NoteHTML/).

import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const OUTPUT_PATH = 'ios/YidhanCore/Tests/Fixtures/web-note-html.json';

// ---------------------------------------------------------------------------
// Cases
// ---------------------------------------------------------------------------

const editor = (name, input, expect, options = {}) => ({ name, source: 'editor', input, expect, ...options });
const imported = (name, input, expect) => ({ name, source: 'import', input, expect });
const verbatim = (name, input, expect) => ({ name, source: 'verbatim', input, expect });

/** The 167-1 spike's 19 editable samples (Samples.swift on PR 332), and the two it refused that 167-3 opens. Already stored forms. */
function spikeEditable() {
  const same = { sameAsInput: true };
  let long = '';
  for (let section = 1; section <= 40; section++) {
    long += `<h2>Section ${section}</h2>`;
    long += `<p>Paragraph ${section} with enough words to wrap onto a second line on a phone screen, so line fragments are not all one height.</p>`;
    long += `<ul><li><p>Point ${section}.1</p></li><li><p>Point ${section}.2 with<br>a hard break</p></li></ul>`;
    long += '<ol><li><p>Step one</p></li><li><p>Step two</p></li></ol>';
  }
  long += '<p>The end.</p>';
  return [
    editor('spike/paragraph', '<p>A plain paragraph.</p>', 'editable', same),
    editor('spike/emptyParagraphs', '<p>First</p><p></p><p></p><p>After two empty paragraphs</p>', 'editable', same),
    editor('spike/hardBreak', '<p>Line one<br>Line two</p>', 'editable', same),
    editor('spike/trailingHardBreak', '<p>Ends with a break<br></p>', 'editable', same),
    editor('spike/headings', '<h1>Heading one</h1><h2>Heading two</h2><h3>Heading three</h3><p>Body text.</p>', 'editable', same),
    editor('spike/endsInHeading', '<p>Body</p><h2>Ends in a heading</h2>', 'editable', same),
    editor('spike/bulletList', '<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>', 'editable', same),
    editor('spike/orderedList', '<ol><li><p>First</p></li><li><p>Second</p></li><li><p>Third</p></li></ol><p></p>', 'editable', same),
    editor('spike/emptyListItem', '<ul><li><p>Before</p></li><li><p></p></li><li><p>After</p></li></ul><p></p>', 'editable', same),
    editor('spike/adjacentLists', '<ul><li><p>a</p></li></ul><ul><li><p>b</p></li></ul><ol><li><p>c</p></li></ol><p></p>', 'editable', same),
    editor('spike/listHardBreak', '<ul><li><p>Item with<br>a hard break</p></li><li><p><strong>Bold</strong> item</p></li></ul><p></p>', 'editable', same),
    editor('spike/marks', '<p><strong>bold</strong> and <em>italic</em> and <strong><em>both</em></strong></p>', 'editable', same),
    editor('spike/overlappingMarks', '<p><strong>bold <em>bold italic</em></strong><em> italic</em></p>', 'editable', same),
    editor('spike/markedBreak', '<p><strong>a<br>b</strong></p>', 'editable', same),
    editor('spike/entities', '<p>Fish &amp; chips &lt;3 &gt; 2&nbsp; spaces "quotes" \'single\'</p>', 'editable', same),
    editor('spike/unicode', '<ul><li><p>café café</p></li><li><p>\u{1f44d}\u{1f3fd} thumbs</p></li><li><p>שלום עולם</p></li></ul><p></p>', 'editable', same),
    editor('spike/emptyParagraphDoc', '<p></p>', 'editable', same),
    // Read-only until 167-3: the text view now keeps an empty last block's kind.
    editor('spike/endsInEmptyHeading', '<p>a</p><h1></h1>', 'editable', same),
    editor('spike/endsInEmptyListItem', '<ul><li><p>a</p></li><li><p></p></li></ul>', 'editable', same),
    imported('spike/emptyString', '', 'editable'),
    editor('spike/long', long, 'editable', same),
  ];
}

/** The spike's other 23 samples, which must open read-only. */
function spikeNotEditable() {
  return [
    editor('spike/taskList', '<ul data-type="taskList"><li data-checked="false" data-type="taskItem"><label><input type="checkbox" disabled=""><span></span></label><div><p>todo</p></div></li></ul><p></p>', 'taskList'),
    editor('spike/codeBlock', '<pre><code>let x = 1</code></pre><p></p>', 'codeBlock'),
    editor('spike/inlineCode', '<p>use <code>x</code></p>', 'inlineCode'),
    editor('spike/link', '<p><a target="_blank" rel="noopener noreferrer nofollow" href="https://example.com">link</a></p>', 'link'),
    verbatim('spike/javascriptLink', '<p><a href="javascript:alert(1)">x</a></p>', 'link'),
    editor('spike/highlight', '<p><mark>marked</mark></p>', 'highlight'),
    editor('spike/underline', '<p><u>under</u></p>', 'underline'),
    editor('spike/strike', '<p><s>struck</s></p>', 'strike'),
    editor('spike/blockquote', '<blockquote><p>quote</p></blockquote>', 'blockquote'),
    editor('spike/horizontalRule', '<p>a</p><hr><p>b</p>', 'horizontalRule'),
    imported('spike/heading4', '<h4>four</h4>', 'headingLevel'),
    editor('spike/textAlign', '<p style="text-align: center;">centred</p>', 'textAlign'),
    editor('spike/nestedList', '<ul><li><p>outer</p><ul><li><p>inner</p></li></ul></li></ul><p></p>', 'nestedList'),
    editor('spike/twoParagraphItem', '<ul><li><p>one</p><p>two</p></li></ul><p></p>', 'listItemContent'),
    verbatim('spike/orderedStart', '<ol start="3"><li><p>three</p></li></ol><p></p>', 'notStoredForm'),
    imported('spike/unknownTag', '<p><span>x</span></p>', 'otherElement'),
    verbatim('spike/unknownAttribute', '<p class="x">x</p>', 'notStoredForm'),
    verbatim('spike/selfClosingBreak', '<p>a<br />b</p>', 'notStoredForm'),
    verbatim('spike/quotEntity', '<p>&quot;x&quot;</p>', 'notStoredForm'),
    imported('spike/wrongMarkOrder', '<p><em><strong>x</strong></em></p>', 'notStoredForm'),
    imported('spike/splitMarks', '<p><strong>a</strong><strong>b</strong></p>', 'notStoredForm'),
    imported('spike/textOutsideBlock', 'loose text', 'looseContent'),
    imported('spike/newlineInText', '<p>a\nb</p>', 'whitespace'),
  ];
}

/** Every block and mark the web editor writes, on its own. */
function everyNodeAndMark() {
  return [
    editor('node/paragraph', '<p>Paragraph</p>', 'editable'),
    editor('node/heading1', '<h1>One</h1><p></p>', 'editable'),
    editor('node/heading2', '<h2>Two</h2><p></p>', 'editable'),
    editor('node/heading3', '<h3>Three</h3><p></p>', 'editable'),
    editor('node/heading4ByEditor', '<h4>Four</h4>', 'editable'),
    imported('node/heading5', '<h5>Five</h5>', 'headingLevel'),
    imported('node/heading6', '<h6>Six</h6>', 'headingLevel'),
    editor('node/bulletList', '<ul><li><p>Bullet</p></li></ul><p></p>', 'editable'),
    editor('node/orderedList', '<ol><li><p>Ordered</p></li></ol><p></p>', 'editable'),
    editor('node/orderedListTwelve', `<ol>${Array.from({ length: 12 }, (_, i) => `<li><p>Item ${i + 1}</p></li>`).join('')}</ol><p></p>`, 'editable'),
    editor('node/orderedStartDroppedBySanitizer', '<ol start="3"><li><p>three</p></li></ol><p></p>', 'editable'),
    editor('node/hardBreak', '<p>a<br>b</p>', 'editable'),
    editor('node/taskListChecked', '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>done</p></li></ul><p></p>', 'taskList'),
    editor('node/taskListUnchecked', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>open</p></li></ul><p></p>', 'taskList'),
    editor('node/taskListNested', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>outer</p><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>inner</p></li></ul></li></ul><p></p>', 'taskList'),
    editor('node/codeBlock', '<pre><code>line one\nline two</code></pre><p></p>', 'codeBlock'),
    editor('node/codeBlockLanguage', '<pre><code class="language-js">const a = 1;</code></pre><p></p>', 'codeBlock'),
    editor('node/blockquote', '<blockquote><p>Quoted</p></blockquote><p></p>', 'blockquote'),
    editor('node/horizontalRule', '<p>above</p><hr><p>below</p>', 'horizontalRule'),
    editor('mark/bold', '<p><strong>bold</strong></p>', 'editable'),
    editor('mark/boldFromB', '<p><b>bold</b></p>', 'editable'),
    editor('mark/italic', '<p><em>italic</em></p>', 'editable'),
    editor('mark/italicFromI', '<p><i>italic</i></p>', 'editable'),
    editor('mark/underline', '<p><u>underline</u></p>', 'underline'),
    editor('mark/strike', '<p><s>strike</s></p>', 'strike'),
    editor('mark/code', '<p><code>code</code></p>', 'inlineCode'),
    editor('mark/highlight', '<p><mark>highlight</mark></p>', 'highlight'),
    editor('mark/link', '<p><a href="https://example.com/a?b=1&amp;c=2">link</a></p>', 'link'),
    editor('mark/mailtoLink', '<p><a href="mailto:someone@example.com">mail</a></p>', 'link'),
    editor('mark/javascriptLinkDroppedByEditor', '<p><a href="javascript:alert(1)">x</a></p>', 'editable'),
    imported('mark/javascriptLinkThroughSanitizer', '<p><a href="javascript:alert(1)">x</a></p>', 'link'),
    ...['left', 'center', 'right', 'justify'].flatMap((align) => [
      editor(`align/p-${align}`, `<p style="text-align: ${align};">aligned</p>`, 'textAlign'),
      editor(`align/h1-${align}`, `<h1 style="text-align: ${align};">aligned</h1><p></p>`, 'textAlign'),
    ]),
    editor('align/h2-center', '<h2 style="text-align: center;">aligned</h2><p></p>', 'textAlign'),
    editor('align/h3-right', '<h3 style="text-align: right;">aligned</h3><p></p>', 'textAlign'),
    imported('align/blockquote', '<blockquote style="text-align: center;"><p>q</p></blockquote>', 'blockquote'),
    editor('mixed/everything', '<h1>Title</h1><p>Some <strong>bold</strong>, <em>italic</em>, <u>under</u>, <s>struck</s>, <code>code</code>, <mark>marked</mark> and <a href="https://example.com">a link</a>.</p><ul><li><p>bullet</p></li></ul><ol><li><p>ordered</p></li></ol><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>task</p></li></ul><blockquote><p>quote</p></blockquote><pre><code>code</code></pre><hr><p style="text-align: center;">centred</p>', 'underline'),
  ];
}

const MARKS = {
  link: ['<a href="https://example.com">', '</a>'],
  bold: ['<strong>', '</strong>'],
  code: ['<code>', '</code>'],
  italic: ['<em>', '</em>'],
  strike: ['<s>', '</s>'],
  underline: ['<u>', '</u>'],
  highlight: ['<mark>', '</mark>'],
};
// ProseMirror orders a text node's marks by the schema's mark order, outermost first.
// The editor's schema gives this order; noteHtmlContract.test.tsx checks it.
const SCHEMA_MARK_ORDER = ['link', 'bold', 'code', 'italic', 'strike', 'underline', 'highlight'];
const READ_ONLY_REASON_FOR_MARK = { link: 'link', code: 'inlineCode', strike: 'strike', underline: 'underline', highlight: 'highlight' };

/** The reason the gate gives for a set of marks: the outermost mark outside the subset. */
function expectForMarks(names) {
  // The code mark excludes every other mark, so the editor keeps only code.
  if (names.includes('code')) return 'inlineCode';
  const outside = SCHEMA_MARK_ORDER.find((name) => names.includes(name) && READ_ONLY_REASON_FOR_MARK[name]);
  return outside ? READ_ONLY_REASON_FOR_MARK[outside] : 'editable';
}

function wrap(names, text) {
  return names.reduceRight((inner, name) => `${MARKS[name][0]}${inner}${MARKS[name][1]}`, text);
}

/** Nested marks written in every order: every ordered pair, and some longer chains. */
function nestedMarks() {
  const names = Object.keys(MARKS);
  const cases = [];
  for (const outer of names) {
    for (const inner of names) {
      if (outer === inner) continue;
      const pair = [outer, inner];
      cases.push(editor(`nested/${outer}-${inner}`, `<p>${wrap(pair, 'x')}</p>`, expectForMarks(pair)));
    }
  }
  const chains = [
    ['italic', 'bold'],
    ['bold', 'italic', 'bold'],
    ['italic', 'italic'],
    ['highlight', 'underline', 'strike', 'italic', 'bold', 'link'],
    ['link', 'bold', 'italic', 'strike', 'underline', 'highlight'],
    ['underline', 'italic', 'bold'],
    ['strike', 'bold', 'italic'],
  ];
  for (const chain of chains) {
    cases.push(editor(`nested/chain-${chain.join('-')}`, `<p>${wrap(chain, 'x')}</p>`, expectForMarks(chain)));
  }
  cases.push(
    editor('nested/partialOverlap', '<p>a<strong>b<em>c</em></strong><em>d</em>e</p>', 'editable'),
    editor('nested/italicAroundBoldRuns', '<p><em>a<strong>b</strong>c</em></p>', 'editable'),
    editor('nested/boldAroundItalicRuns', '<p><strong>a<em>b</em>c</strong></p>', 'editable'),
    editor('nested/splitMarksJoined', '<p><strong>a</strong><strong>b</strong></p>', 'editable'),
    editor('nested/emptyMarkDropped', '<p>a<strong></strong>b</p>', 'editable'),
    editor('nested/markAcrossBreak', '<p><em>a<br>b</em></p>', 'editable'),
    editor('nested/markStartsAtBreak', '<p>a<br><strong>b</strong></p>', 'editable'),
    editor('nested/markEndsAtBreak', '<p><strong>a</strong><br>b</p>', 'editable'),
    editor('nested/breakInsideBothMarks', '<p><strong><em>a<br>b</em></strong></p>', 'editable'),
    editor('nested/marksInHeading', '<h2><strong>a</strong> <em>b</em></h2><p></p>', 'editable'),
    editor('nested/marksInList', '<ol><li><p><em>a</em><strong>b</strong></p></li></ol><p></p>', 'editable'),
    editor('nested/spaceBetweenMarks', '<p><strong>a</strong> <em>b</em></p>', 'editable'),
  );
  return cases;
}

function entitiesAndText() {
  return [
    editor('entities/ampersandLessGreater', '<p>&amp; &lt; &gt; &amp;amp; &lt;p&gt;</p>', 'editable'),
    editor('entities/quotesBecomeLiteral', '<p>&quot;double&quot; &#39;single&#39; &apos;apos&apos;</p>', 'editable'),
    editor('entities/namedBecomeCharacters', '<p>&copy; &eacute; &mdash; &hellip; &euro;</p>', 'editable'),
    editor('entities/numericBecomeCharacters', '<p>&#233; &#xE9; &#x1F600;</p>', 'editable'),
    editor('entities/nbspKept', '<p>a&nbsp;b&nbsp;&nbsp;c &nbsp;d</p>', 'editable'),
    editor('entities/nbspOnly', '<p>&nbsp;</p>', 'editable'),
    editor('entities/nbspEdges', '<p>&nbsp;a&nbsp;</p>', 'editable'),
    editor('entities/scriptAsText', '<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>', 'editable'),
    editor('entities/inHeadingAndList', '<h1>A &amp; B</h1><ul><li><p>&lt;tag&gt;</p></li></ul><p></p>', 'editable'),
    editor('entities/inMarks', '<p><strong>&amp;</strong><em>&lt;</em></p>', 'editable'),
    verbatim('entities/numericNotStored', '<p>&#38;</p>', 'notStoredForm'),
    verbatim('entities/namedNotStored', '<p>&copy;</p>', 'notStoredForm'),
    verbatim('entities/gtUnescaped', '<p>a > b</p>', 'notStoredForm'),
  ];
}

function emptiness() {
  return [
    imported('empty/emptyString', '', 'editable'),
    editor('empty/emptyStringByEditor', '', 'editable'),
    editor('empty/oneEmptyParagraph', '<p></p>', 'editable'),
    editor('empty/threeEmptyParagraphs', '<p></p><p></p><p></p>', 'editable'),
    editor('empty/emptyThenText', '<p></p><p>text</p>', 'editable'),
    editor('empty/textThenEmpty', '<p>text</p><p></p>', 'editable'),
    editor('empty/emptyBetweenLists', '<ul><li><p>a</p></li></ul><p></p><ol><li><p>b</p></li></ol><p></p>', 'editable'),
    editor('empty/emptyHeadingInMiddle', '<h2></h2><p>after</p>', 'editable'),
    editor('empty/emptyFirstItem', '<ul><li><p></p></li><li><p>b</p></li></ul><p></p>', 'editable'),
    editor('empty/onlyBreak', '<p><br></p>', 'editable'),
    editor('empty/twoBreaks', '<p><br><br></p>', 'editable'),
    editor('empty/leadingBreak', '<p><br>after</p>', 'editable'),
    editor('empty/endsInHeading', '<p>a</p><h3>end</h3>', 'editable'),
    editor('empty/endsInList', '<p>a</p><ul><li><p>end</p></li></ul>', 'editable'),
    editor('empty/endsInOrderedList', '<ol><li><p>end</p></li></ol>', 'editable'),
    editor('empty/onlyHeading', '<h1>alone</h1>', 'editable'),
    imported('empty/emptyList', '<ul></ul>', 'emptyList'),
    imported('empty/emptyListItem', '<ul><li></li></ul><p></p>', 'listItemContent'),
    imported('empty/bareListItem', '<ul><li>bare</li></ul><p></p>', 'listItemContent'),
  ];
}

function unicode() {
  return [
    editor('unicode/composed', '<p>café</p>', 'editable'),
    editor('unicode/decomposed', '<p>café</p>', 'editable'),
    editor('unicode/bothInOne', '<p>café café</p>', 'editable'),
    editor('unicode/decomposedInHeading', '<h1>café</h1><p></p>', 'editable'),
    editor('unicode/emojiSkinTone', '<p>\u{1f44d}\u{1f3fd}</p>', 'editable'),
    editor('unicode/emojiZwj', '<p>\u{1f468}‍\u{1f469}‍\u{1f467}‍\u{1f466} family</p>', 'editable'),
    editor('unicode/flag', '<p>\u{1f1ee}\u{1f1f3} \u{1f1eb}\u{1f1f7}</p>', 'editable'),
    editor('unicode/variationSelector', '<p>❤️ ❤</p>', 'editable'),
    editor('unicode/hebrew', '<p>שלום עולם</p>', 'editable'),
    editor('unicode/arabic', '<p>مرحبا بالعالم</p>', 'editable'),
    editor('unicode/mixedDirection', '<p>abc שלום 123 <strong>مرحبا</strong> def</p>', 'editable'),
    editor('unicode/rtlList', '<ol><li><p>אחד</p></li><li><p>שתיים</p></li></ol><p></p>', 'editable'),
    editor('unicode/tamil', '<p>மித்திறன்</p>', 'editable'),
    editor('unicode/cjk', '<p>日本語 中文 한국어</p>', 'editable'),
    editor('unicode/zeroWidth', '<p>a​b‌c‍d﻿e</p>', 'editable'),
    editor('unicode/directionMarks', '<p>a‎b‏c‪d‬e</p>', 'editable'),
    editor('unicode/astralMath', '<p>\u{1d400}\u{1d401}</p>', 'editable'),
    editor('unicode/lineSeparatorByEditor', '<p>a b</p>', 'whitespace'),
    editor('unicode/paragraphSeparatorByEditor', '<p>a b</p>', 'whitespace'),
  ];
}

/** ProseMirror collapses ASCII whitespace when it loads HTML. */
function whitespace() {
  return [
    editor('whitespace/doubleSpaceCollapsed', '<p>a  b</p>', 'editable'),
    editor('whitespace/leadingAndTrailingDropped', '<p>  a  </p>', 'editable'),
    editor('whitespace/tabsAndNewlinesCollapsed', '<p>a\tb\nc\r\nd</p>', 'editable'),
    editor('whitespace/spaceBeforeBreakKept', '<p>a <br>b</p>', 'editable'),
    editor('whitespace/spaceAfterBreakDropped', '<p>a<br> b</p>', 'editable'),
    editor('whitespace/spaceBetweenMarksKept', '<p><strong>a </strong>b</p>', 'editable'),
    editor('whitespace/betweenBlocksDropped', '<p>a</p>\n  <p>b</p>', 'editable'),
    editor('whitespace/nbspAndSpaceMixed', '<p>a&nbsp; &nbsp;b</p>', 'editable'),
    imported('whitespace/doubleSpaceByImport', '<p>a  b</p>', 'editable'),
    imported('whitespace/leadingSpaceByImport', '<p> a</p>', 'editable'),
    imported('whitespace/trailingSpaceByImport', '<p>a </p>', 'editable'),
    imported('whitespace/spaceAfterBreakByImport', '<p>a<br> b</p>', 'editable'),
    imported('whitespace/tabByImport', '<p>a\tb</p>', 'whitespace'),
    imported('whitespace/newlineByImport', '<p>a\nb</p>', 'whitespace'),
    imported('whitespace/carriageReturnByImport', '<p>a\rb</p>', 'whitespace'),
    imported('whitespace/lineSeparatorByImport', '<p>a b</p>', 'whitespace'),
    imported('whitespace/betweenBlocksByImport', '<p>a</p>\n<p>b</p>', 'notStoredForm'),
    imported('whitespace/newlineInListByImport', '<ul>\n<li><p>a</p></li>\n</ul>', 'notStoredForm'),
  ];
}

/** HTML the gate must refuse rather than repair. */
function refusals() {
  return [
    editor('refuse/nestedOrderedInBullet', '<ul><li><p>a</p><ol><li><p>b</p></li></ol></li></ul><p></p>', 'nestedList'),
    editor('refuse/nestedTaskInBullet', '<ul><li><p>a</p><ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>b</p></li></ul></li></ul><p></p>', 'nestedList'),
    // The editor lifts the heading out of the item and leaves an empty paragraph there.
    editor('refuse/headingInListItemByEditor', '<ul><li><h2>head</h2></li></ul><p></p>', 'editable'),
    imported('refuse/headingInListItem', '<ul><li><h2>head</h2></li></ul><p></p>', 'listItemContent'),
    editor('refuse/blockquoteInListItem', '<ul><li><p>a</p><blockquote><p>b</p></blockquote></li></ul><p></p>', 'listItemContent'),
    editor('refuse/listInBlockquote', '<blockquote><ul><li><p>a</p></li></ul></blockquote><p></p>', 'blockquote'),
    verbatim('refuse/boldTagB', '<p><b>x</b></p>', 'notStoredForm'),
    verbatim('refuse/italicTagI', '<p><i>x</i></p>', 'notStoredForm'),
    imported('refuse/emptyMark', '<p><strong></strong></p>', 'notStoredForm'),
    imported('refuse/sameMarkTwice', '<p><strong><strong>x</strong></strong></p>', 'notStoredForm'),
    imported('refuse/italicOutsideBold', '<p><em>a<strong>b</strong></em></p>', 'notStoredForm'),
    imported('refuse/div', '<div><p>x</p></div>', 'otherElement'),
    imported('refuse/spanAroundBlock', '<span><p>x</p></span>', 'otherElement'),
    imported('refuse/label', '<p><label>x</label></p>', 'otherElement'),
    imported('refuse/dataTypeOnParagraph', '<p data-type="x">x</p>', 'attribute'),
    imported('refuse/dataTypeOnBulletList', '<ul data-type="x"><li><p>a</p></li></ul><p></p>', 'attribute'),
    imported('refuse/targetOnStrong', '<p><strong target="_blank">x</strong></p>', 'attribute'),
    imported('refuse/looseTextAfterBlock', '<p>a</p>b', 'looseContent'),
    imported('refuse/looseBreak', '<br>', 'looseContent'),
    imported('refuse/looseStrong', '<strong>x</strong>', 'looseContent'),
    imported('refuse/strayTextInList', '<ul>stray<li><p>a</p></li></ul><p></p>', 'listItemContent'),
    verbatim('refuse/uppercaseTag', '<P>x</P>', 'notStoredForm'),
    verbatim('refuse/styleNotTextAlign', '<p style="color: red;">x</p>', 'attribute'),
    verbatim('refuse/unknownAttributeOnHeading', '<h1 id="x">x</h1><p></p>', 'notStoredForm'),
    verbatim('refuse/singleQuotedAttribute', "<p style='text-align: center;'>x</p>", 'textAlign'),
    verbatim('refuse/unclosedParagraph', '<p>x', 'notStoredForm'),
    verbatim('refuse/comment', '<p>a<!-- note -->b</p>', 'notStoredForm'),
    verbatim('refuse/script', '<p>a</p><script>alert(1)</script>', 'notStoredForm'),
    verbatim('refuse/selfClosingBreakInList', '<ul><li><p>a<br/>b</p></li></ul><p></p>', 'notStoredForm'),
    verbatim('refuse/nbspLiteral', '<p>a b</p>', 'notStoredForm'),
  ];
}

export function corpusCases() {
  return [
    ...spikeEditable(),
    ...spikeNotEditable(),
    ...everyNodeAndMark(),
    ...nestedMarks(),
    ...entitiesAndText(),
    ...emptiness(),
    ...unicode(),
    ...whitespace(),
    ...refusals(),
  ];
}

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

/** Puts a jsdom window's globals on globalThis, as Vitest's jsdom environment does. */
async function installDom() {
  const { JSDOM } = await import('jsdom');
  const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost/' });
  const { window } = dom;
  Object.defineProperty(globalThis, 'window', { configurable: true, value: window });
  for (const key of Object.getOwnPropertyNames(window)) {
    if (key in globalThis) continue;
    Object.defineProperty(globalThis, key, { configurable: true, get: () => window[key] });
  }
  return () => window.close();
}

async function loadPipeline(root) {
  const { createServer } = await import('vite');
  const server = await createServer({
    root,
    configFile: false,
    logLevel: 'error',
    appType: 'custom',
    // No listener, no websocket, no file watcher: this only compiles and runs modules.
    server: { middlewareMode: true, hmr: false, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true, include: [] },
  });
  const pipeline = await server.ssrLoadModule('/src/test/noteHtmlPipeline.ts');
  return { pipeline, close: () => server.close() };
}

function toAsciiJson(value) {
  const json = JSON.stringify(value, null, 2);
  return `${json.replace(/[\u007f-￿]/g, (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)}\n`;
}

const utf8Hex = (text) => Buffer.from(text, 'utf8').toString('hex');

export async function buildCorpus(root = process.cwd()) {
  const closeDom = await installDom();
  const { pipeline, close } = await loadPipeline(root);
  try {
    const cases = corpusCases();
    const names = new Set();
    const out = cases.map((entry) => {
      assert.ok(!names.has(entry.name), `duplicate case name ${entry.name}`);
      names.add(entry.name);
      const record = { name: entry.name, source: entry.source, expect: entry.expect, input: entry.input };
      if (entry.source === 'editor') {
        const forms = pipeline.editorStoredForms(entry.input);
        record.stored = forms.stored;
        record.storedAfterFirstTransaction = forms.storedAfterFirstTransaction;
        // The stored form is a fixed point: loading it again changes nothing.
        assert.equal(pipeline.editorStoredForms(forms.stored).stored, forms.stored, `${entry.name}: the stored form is not stable in the editor`);
        if (entry.sameAsInput) assert.equal(forms.stored, entry.input, `${entry.name}: the spike sample is not the stored form`);
      } else if (entry.source === 'import') {
        record.stored = pipeline.importStoredForm(entry.input);
      } else {
        assert.equal(entry.source, 'verbatim');
        assert.notEqual(pipeline.importStoredForm(entry.input), entry.input, `${entry.name}: the sanitizer keeps this, so it is not verbatim-only`);
        record.stored = entry.input;
      }
      // Byte for byte, so a composed and a decomposed spelling never compare equal.
      record.storedUtf8Hex = utf8Hex(record.stored);
      return record;
    });
    return {
      about: [
        'The note HTML corpus, written by the web code. Do not edit: run node scripts/note-html-corpus.mjs.',
        'Every case is synthetic. No real note content.',
      ],
      schemaMarkOrder: SCHEMA_MARK_ORDER,
      cases: out,
    };
  } finally {
    await close();
    closeDom();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const outputFile = resolve(process.cwd(), OUTPUT_PATH);
  const fresh = toAsciiJson(await buildCorpus());
  if (process.argv.includes('--check')) {
    let committed = '';
    try {
      committed = readFileSync(outputFile, 'utf8');
    } catch {
      // Missing counts as stale.
    }
    if (committed !== fresh) {
      console.error(`${OUTPUT_PATH} is stale. Run: node scripts/note-html-corpus.mjs`);
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
