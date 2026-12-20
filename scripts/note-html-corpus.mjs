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
//   edit      a stored form, then an edit made in the editor: keys through its real
//             keymaps, and the toolbar's list and block commands. Records what the web
//             stores after the edit and where its caret ends. The iOS editor replays the
//             same steps (EditorListCorpusTests.swift) and must store the same bytes.
//             Where iOS differs on purpose, `ios` gives what it stores, `why`, and a
//             `reason`: `outsideSubset` (the web's result is outside v1) or
//             `trailingParagraph` (the web's TrailingNode paragraph exists before the
//             edit; iOS adds it only on save).
//             Places are [textblock index, offset in it]; see `EditPoint` in
//             src/test/noteHtmlPipeline.ts.
//             The paste cases (167-5) paste HTML or plain text through the editor's own
//             paste handling; the typing cases type one character at a time with
//             SmartTypography on, its default. iOS replays them in the same test.
//   checklistEdit
//             an edit case with a step the shared pipeline has no step for: the
//             checklist button (`{ command: 'taskList' }`) or a tap on a task item's box
//             (`{ check: n }`, n a textblock index). The script runs those on the same
//             headless editor (`runChecklistEdit`); see `checklistCommandEdits`. iOS
//             replays them with the edit cases, and the contract test in the web's real
//             editor.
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
const edit = (name, input, steps, ios) => ({ name, source: 'edit', input, expect: 'editable', steps, ...(ios ? { ios } : {}) });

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
    // Read-only until 178: the editor now holds lists inside list items.
    editor('spike/nestedList', '<ul><li><p>outer</p><ul><li><p>inner</p></li></ul></li></ul><p></p>', 'editable', same),
  ];
}

/** The spike's other 22 samples, which must open read-only. */
function spikeNotEditable() {
  return [
    editor('spike/taskList', '<ul data-type="taskList"><li data-checked="false" data-type="taskItem"><label><input type="checkbox" disabled=""><span></span></label><div><p>todo</p></div></li></ul><p></p>', 'editable'),
    editor('spike/codeBlock', '<pre><code>let x = 1</code></pre><p></p>', 'editable'),
    editor('spike/inlineCode', '<p>use <code>x</code></p>', 'editable'),
    editor('spike/link', '<p><a target="_blank" rel="noopener noreferrer nofollow" href="https://example.com">link</a></p>', 'editable'),
    verbatim('spike/javascriptLink', '<p><a href="javascript:alert(1)">x</a></p>', 'link'),
    editor('spike/highlight', '<p><mark>marked</mark></p>', 'editable'),
    editor('spike/underline', '<p><u>under</u></p>', 'editable'),
    editor('spike/strike', '<p><s>struck</s></p>', 'editable'),
    editor('spike/blockquote', '<blockquote><p>quote</p></blockquote>', 'editable'),
    editor('spike/horizontalRule', '<p>a</p><hr><p>b</p>', 'editable'),
    imported('spike/heading4', '<h4>four</h4>', 'headingLevel'),
    editor('spike/textAlign', '<p style="text-align: center;">centred</p>', 'editable'),
    editor('spike/twoParagraphItem', '<ul><li><p>one</p><p>two</p></li></ul><p></p>', 'editable'),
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
    editor('node/taskListChecked', '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>done</p></li></ul><p></p>', 'editable'),
    editor('node/taskListUnchecked', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>open</p></li></ul><p></p>', 'editable'),
    editor('node/taskListNested', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>outer</p><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>inner</p></li></ul></li></ul><p></p>', 'editable'),
    editor('node/codeBlock', '<pre><code>line one\nline two</code></pre><p></p>', 'editable'),
    editor('node/codeBlockLanguage', '<pre><code class="language-js">const a = 1;</code></pre><p></p>', 'editable'),
    editor('node/blockquote', '<blockquote><p>Quoted</p></blockquote><p></p>', 'editable'),
    editor('node/horizontalRule', '<p>above</p><hr><p>below</p>', 'editable'),
    editor('mark/bold', '<p><strong>bold</strong></p>', 'editable'),
    editor('mark/boldFromB', '<p><b>bold</b></p>', 'editable'),
    editor('mark/italic', '<p><em>italic</em></p>', 'editable'),
    editor('mark/italicFromI', '<p><i>italic</i></p>', 'editable'),
    editor('mark/underline', '<p><u>underline</u></p>', 'editable'),
    editor('mark/strike', '<p><s>strike</s></p>', 'editable'),
    editor('mark/code', '<p><code>code</code></p>', 'editable'),
    editor('mark/highlight', '<p><mark>highlight</mark></p>', 'editable'),
    // 171-1: the other spellings the web reads, and what it stores for each.
    editor('mark/strikeFromDel', '<p><del>struck</del></p>', 'editable'),
    editor('mark/strikeFromStrikeTag', '<p><strike>struck</strike></p>', 'editable'),
    editor('mark/underlineFromStyle', '<p><span style="text-decoration: underline">under</span></p>', 'editable'),
    editor('mark/strikeFromStyle', '<p><span style="text-decoration: line-through">struck</span></p>', 'editable'),
    editor('mark/bothDecorationsFromStyle', '<p><span style="text-decoration: underline line-through">both</span></p>', 'editable'),
    editor('mark/highlightColourDropped', '<p><mark data-color="#ffcc00" style="background-color: #ffcc00; color: inherit">warm</mark></p>', 'editable'),
    editor('mark/classesDropped', '<p><u class="x">u</u><s class="y">s</s><code class="z">c</code><mark class="w">m</mark></p>', 'editable'),
    editor('mark/codeWithBreak', '<p><code>a<br>b</code></p>', 'editable'),
    editor('mark/codeKeepsEntities', '<p><code>&lt;div&gt; &amp;&amp; a</code></p>', 'editable'),
    editor('mark/codeKeepsStraightQuotes', '<p><code>"x" -- \'y\' ...</code></p>', 'editable'),
    editor('mark/highlightAcrossBreak', '<p><mark>a<br>b</mark></p>', 'editable'),
    editor('mark/allFourInAHeading', '<h2><u>u</u> <s>s</s> <code>c</code> <mark>m</mark></h2><p></p>', 'editable'),
    editor('mark/allFourInAList', '<ol><li><p><u>u</u><s>s</s><code>c</code><mark>m</mark></p></li></ol><p></p>', 'editable'),
    editor('mark/link', '<p><a href="https://example.com/a?b=1&amp;c=2">link</a></p>', 'editable'),
    editor('mark/mailtoLink', '<p><a href="mailto:someone@example.com">mail</a></p>', 'editable'),
    editor('mark/javascriptLinkDroppedByEditor', '<p><a href="javascript:alert(1)">x</a></p>', 'editable'),
    imported('mark/javascriptLinkThroughSanitizer', '<p><a href="javascript:alert(1)">x</a></p>', 'link'),
    ...['left', 'center', 'right', 'justify'].flatMap((align) => [
      editor(`align/p-${align}`, `<p style="text-align: ${align};">aligned</p>`, 'editable'),
      editor(`align/h1-${align}`, `<h1 style="text-align: ${align};">aligned</h1><p></p>`, 'editable'),
    ]),
    editor('align/h2-center', '<h2 style="text-align: center;">aligned</h2><p></p>', 'editable'),
    editor('align/h3-right', '<h3 style="text-align: right;">aligned</h3><p></p>', 'editable'),
    imported('align/blockquote', '<blockquote style="text-align: center;"><p>q</p></blockquote>', 'attribute'),
    editor('mixed/everything', '<h1>Title</h1><p>Some <strong>bold</strong>, <em>italic</em>, <u>under</u>, <s>struck</s>, <code>code</code>, <mark>marked</mark> and <a href="https://example.com">a link</a>.</p><ul><li><p>bullet</p></li></ul><ol><li><p>ordered</p></li></ol><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>task</p></li></ul><blockquote><p>quote</p></blockquote><pre><code>code</code></pre><hr><p style="text-align: center;">centred</p>', 'editable'),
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
      // Every mark is in the subset since 171-2; code drops the others in the editor.
      cases.push(editor(`nested/${outer}-${inner}`, `<p>${wrap(pair, 'x')}</p>`, 'editable'));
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
    cases.push(editor(`nested/chain-${chain.join('-')}`, `<p>${wrap(chain, 'x')}</p>`, 'editable'));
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
    // 171-1: inside the four marks, composed and decomposed keep their bytes.
    editor('unicode/composedInCode', '<p><code>caf\u00e9</code></p>', 'editable'),
    editor('unicode/decomposedInUnderline', '<p><u>cafe\u0301</u></p>', 'editable'),
    editor('unicode/bothInStrike', '<p><s>caf\u00e9 cafe\u0301</s></p>', 'editable'),
    editor('unicode/decomposedInHighlight', '<p><mark>cafe\u0301</mark> cafe\u0301</p>', 'editable'),
    editor('unicode/emojiZwjInCode', '<p><code>\u{1f468}\u200d\u{1f469}\u200d\u{1f467}</code></p>', 'editable'),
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

/**
 * Lists inside list items (178). Tiptap's list item is a paragraph followed by any
 * blocks; the iOS editor holds a paragraph followed by bullet or numbered lists, at any
 * depth. Anything else in an item still opens read-only.
 */
function nestedLists() {
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const ul = (...items) => `<ul>${items.join('')}</ul>`;
  const ol = (...items) => `<ol>${items.join('')}</ol>`;
  const task = (text) => `<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>${text}</p></li></ul>`;
  return [
    editor('nested/orderedInBullet', `${ul(li('a', ol(li('b'))))}<p></p>`, 'editable'),
    editor('nested/bulletInOrdered', `${ol(li('a', ul(li('b'), li('c'))), li('d'))}<p></p>`, 'editable'),
    editor('nested/threeLevels', `${ul(li('a', ul(li('b', ul(li('c'))))), li('d'))}<p></p>`, 'editable'),
    editor('nested/mixedThreeLevels', `${ol(li('a', ul(li('b', ol(li('c'), li('d'))))))}<p></p>`, 'editable'),
    editor('nested/sixLevels', `${ul(li('1', ul(li('2', ul(li('3', ul(li('4', ul(li('5', ul(li('6'))))))))))))}<p></p>`, 'editable'),
    editor('nested/twoListsInOneItem', `${ul(li('a', ol(li('b')), ul(li('c'))))}<p></p>`, 'editable'),
    editor('nested/twoBulletListsInOneItem', `${ul(li('a', ul(li('b')), ul(li('c'))))}<p></p>`, 'editable'),
    editor('nested/everyItemNested', `${ol(li('a', ol(li('a1'))), li('b', ol(li('b1'))))}<p></p>`, 'editable'),
    editor('nested/emptyItems', `${ul(li('', ul(li(''))), li(''))}<p></p>`, 'editable'),
    editor('nested/marksAndBreaks', `${ul(li('<strong>a</strong>', ul(li('b<br><em>c</em>'))))}<p></p>`, 'editable'),
    editor('nested/endsInNestedList', `<p>a</p>${ul(li('b', ul(li('c'))))}`, 'editable'),
    editor('nested/endsInEmptyNestedItem', `${ul(li('b', ul(li(''))))}`, 'editable'),
    editor('nested/spacesInNestedItem', `${ul(li('a', ul(li('b&nbsp; c&nbsp;'))))}<p></p>`, 'editable'),
    // The editor fills an item that starts with a list with an empty paragraph.
    editor('nested/itemStartsWithListByEditor', '<ul><li><ul><li><p>b</p></li></ul></li></ul><p></p>', 'editable'),
    imported('nested/itemStartsWithList', '<ul><li><ul><li><p>b</p></li></ul></li></ul><p></p>', 'listItemContent'),
    // Task lists nest too (178-2).
    editor('nested/taskListInOrdered', `${ol(li('a', task('b')))}<p></p>`, 'editable'),
    editor('nested/bulletInTaskItem', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>a</p><ul><li><p>b</p></li></ul></li></ul><p></p>', 'editable'),
    // Still read-only: what else an item can hold, and what the nested items hold.
    editor('nested/paragraphAfterNestedList', `${ul('<li><p>a</p><ul><li><p>b</p></li></ul><p>c</p></li>')}<p></p>`, 'editable'),
    editor('nested/twoParagraphsThenList', `${ul('<li><p>a</p><p>b</p><ul><li><p>c</p></li></ul></li>')}<p></p>`, 'editable'),
    editor('nested/twoParagraphsInNestedItem', `${ul(li('a', ul('<li><p>b</p><p>c</p></li>')))}<p></p>`, 'editable'),
    editor('nested/blockquoteInNestedItem', `${ul(li('a', ul('<li><p>b</p><blockquote><p>q</p></blockquote></li>')))}<p></p>`, 'editable'),
    editor('nested/headingAfterNestedList', `${ul('<li><p>a</p><ul><li><p>b</p></li></ul><h2>h</h2></li>')}<p></p>`, 'editable'),
    editor('nested/linkInNestedItem', `${ul(li('a', ul(li('<a href="https://example.com">b</a>'))))}<p></p>`, 'editable'),
    editor('nested/codeInNestedItem', `${ul(li('a', ul(li('<code>b</code>'))))}<p></p>`, 'editable'),
    editor('nested/codeBlockInNestedItem', `${ul(li('a', ul('<li><p>b</p><pre><code>c</code></pre></li>')))}<p></p>`, 'editable'),
    editor('nested/underlineInNestedItem', `${ul(li('a', ul(li('<u>b</u>'))))}<p></p>`, 'editable'),
    editor('nested/alignedNestedItem', `${ul(li('a', ul('<li><p style="text-align: center;">b</p></li>')))}<p></p>`, 'editable'),
    imported('nested/emptyNestedList', '<ul><li><p>a</p><ul></ul></li></ul><p></p>', 'emptyList'),
    imported('nested/attributeOnNestedList', '<ul><li><p>a</p><ul data-type="x"><li><p>b</p></li></ul></li></ul><p></p>', 'attribute'),
    imported('nested/newlineInNestedList', '<ul><li><p>a</p>\n<ul><li><p>b</p></li></ul></li></ul><p></p>', 'notStoredForm'),
  ];
}

/** HTML the gate must refuse rather than repair. */
function refusals() {
  return [
    editor('refuse/nestedTaskInBullet', '<ul><li><p>a</p><ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>b</p></li></ul></li></ul><p></p>', 'editable'),
    // The editor lifts the heading out of the item and leaves an empty paragraph there.
    editor('refuse/headingInListItemByEditor', '<ul><li><h2>head</h2></li></ul><p></p>', 'editable'),
    imported('refuse/headingInListItem', '<ul><li><h2>head</h2></li></ul><p></p>', 'listItemContent'),
    editor('refuse/blockquoteInListItem', '<ul><li><p>a</p><blockquote><p>b</p></blockquote></li></ul><p></p>', 'editable'),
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
    verbatim('refuse/singleQuotedAttribute', "<p style='text-align: center;'>x</p>", 'notStoredForm'),
    verbatim('refuse/unclosedParagraph', '<p>x', 'notStoredForm'),
    verbatim('refuse/comment', '<p>a<!-- note -->b</p>', 'notStoredForm'),
    verbatim('refuse/script', '<p>a</p><script>alert(1)</script>', 'notStoredForm'),
    verbatim('refuse/selfClosingBreakInList', '<ul><li><p>a<br/>b</p></li></ul><p></p>', 'notStoredForm'),
    // 171-1: marks the editor holds, in forms the web's editor never stores.
    imported('refuse/highlightColourByImport', '<p><mark data-color="#ffcc00">x</mark></p>', 'notStoredForm'),
    imported('refuse/dataAttributeOnStrikeByImport', '<p><s data-x="1">x</s></p>', 'notStoredForm'),
    imported('refuse/boldInsideCodeByImport', '<p><code><strong>a</strong></code></p>', 'notStoredForm'),
    imported('refuse/codeInsideItalicByImport', '<p><em><code>a</code></em></p>', 'notStoredForm'),
    imported('refuse/underlineOutsideStrike', '<p><u><s>x</s></u></p>', 'notStoredForm'),
    imported('refuse/highlightOutsideItalic', '<p><mark><em>x</em></mark></p>', 'notStoredForm'),
    imported('refuse/splitUnderline', '<p><u>a</u><u>b</u></p>', 'notStoredForm'),
    imported('refuse/emptyCode', '<p>a<code></code>b</p>', 'notStoredForm'),
    verbatim('refuse/delTag', '<p><del>x</del></p>', 'notStoredForm'),
    verbatim('refuse/strikeTag', '<p><strike>x</strike></p>', 'notStoredForm'),
    verbatim('refuse/markWithClass', '<p><mark class="x">x</mark></p>', 'notStoredForm'),
    verbatim('refuse/codeWithStyle', '<p><code style="color: red;">x</code></p>', 'attribute'),
    // 171-1: the four marks open editable only when nothing else outside the subset is there.
    editor('mixed/codeMarkWithQuote', '<p><code>a</code></p><blockquote><p>q</p></blockquote>', 'editable'),
    editor('mixed/highlightWithCodeBlock', '<p><mark>a</mark></p><pre><code>x</code></pre><p></p>', 'editable'),
    editor('mixed/strikeWithRule', '<p><s>a</s></p><hr><p>b</p>', 'editable'),
    editor('refuse/underlineAligned', '<p style="text-align: center;"><u>a</u></p>', 'editable'),
    editor('refuse/marksInATwoParagraphItem', '<ul><li><p><u>a</u></p><p><code>b</code></p></li></ul><p></p>', 'editable'),
    imported('refuse/underlineInHeadingFour', '<h4><u>a</u></h4>', 'headingLevel'),
    verbatim('refuse/nbspLiteral', '<p>a b</p>', 'notStoredForm'),
  ];
}

/**
 * List editing (167-4): what the web stores after each list key and command. Every
 * input is already a stored form. The `ios` differences all come from the editor's limit
 * of one paragraph per item (nesting came with 178).
 */
function listEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const type = (text) => ({ type: text });
  const command = (name) => ({ command: name });
  const ul = (...items) => `<ul>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ol>`;
  return [
    // Return
    edit('list/returnInsideItem', `${ul('abcd', 'x')}<p></p>`, [at(0, 2), key('Enter')]),
    edit('list/returnAtEndOfItem', `${ul('abcd', 'x')}<p></p>`, [at(0, 4), key('Enter')]),
    edit('list/returnAtStartOfItem', `${ul('abcd', 'x')}<p></p>`, [at(0, 0), key('Enter')]),
    edit('list/returnInEmptyLastItem', `${ol('a', '')}<p>z</p>`, [at(1, 0), key('Enter')]),
    edit('list/returnInEmptyMiddleItem', `${ol('a', '', 'c')}<p></p>`, [at(1, 0), key('Enter')]),
    edit('list/returnInEmptyFirstItem', `${ol('', 'b')}<p></p>`, [at(0, 0), key('Enter')]),
    edit('list/returnInEmptyOnlyItem', `${ul('')}<p></p>`, [at(0, 0), key('Enter')]),
    edit('list/returnInEmptyOnlyItemAtEnd', `<p>q</p>${ul('')}`, [at(1, 0), key('Enter')], {
      stored: '<p>q</p><p></p>',
      why: 'The note ends in a list, so the web added its trailing paragraph before the edit; the lifted item makes a second one. iOS adds the trailing paragraph only on save, and the lifted item already is one.',
      reason: 'trailingParagraph',
    }),
    edit('list/returnTwiceLeavesTheList', `${ul('ab')}<p>z</p>`, [at(0, 2), key('Enter'), key('Enter')]),
    edit('list/returnInsideBoldThenTyped', `${ul('<strong>abcd</strong>')}<p></p>`, [at(0, 2), key('Enter'), type('X')]),
    edit('list/returnAtEndOfBoldThenTyped', `${ul('<strong>abcd</strong>')}<p></p>`, [at(0, 4), key('Enter'), type('X')]),
    edit('list/returnTwiceDropsItalic', `${ul('<em>ab</em>')}<p></p>`, [at(0, 2), key('Enter'), key('Enter'), type('x')]),
    edit('list/returnAfterHardBreak', `${ul('ab<br>cd')}<p></p>`, [at(0, 3), key('Enter')]),
    edit('list/returnBeforeBoldHardBreak', `${ul('<strong>a<br>b</strong>')}<p></p>`, [at(0, 1), key('Enter')]),
    edit('list/returnOverSelectionInItem', `${ul('abcd')}<p></p>`, [select([0, 1], [0, 3]), key('Enter')]),
    edit('list/returnOverSelectionParagraphToItem', `<p>abcd</p>${ul('efgh')}<p></p>`, [select([0, 2], [1, 2]), key('Enter')]),
    edit('list/returnOverSelectionAcrossItems', `${ul('abcd', 'efgh')}<p></p>`, [select([0, 2], [1, 2]), key('Enter')]),
    edit('list/returnOverSelectionItemToParagraph', `${ul('abcd')}<p>efgh</p>`, [select([0, 2], [1, 2]), key('Enter')]),
    edit('list/liftedThenTyped', `${ol('a', '', 'c')}<p></p>`, [at(1, 0), key('Enter'), type('x')]),
    edit('list/liftedThenBackspace', `${ol('a', '', 'c')}<p></p>`, [at(1, 0), key('Enter'), key('Backspace')]),
    edit('list/liftedThenDelete', `${ol('a', '', 'c')}<p></p>`, [at(1, 0), key('Enter'), key('Delete')]),

    // Backspace
    edit('list/backspaceInsideItem', `${ul('abc')}<p></p>`, [at(0, 2), key('Backspace')]),
    edit('list/backspaceAtStartOfFirstItem', `<p>q</p>${ul('ab', 'cd')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfFirstItemOfNote', `${ul('ab', 'cd')}<p></p>`, [at(0, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfMiddleItem', `${ol('ab', 'cd', 'ef')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfLastItem', `${ol('ab', 'cd')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfOnlyItem', `<p>q</p>${ul('ab')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfOnlyItemOfNote', `${ul('ab')}<p></p>`, [at(0, 0), key('Backspace')]),
    edit('list/backspaceInEmptyOnlyItemOfNote', `${ul('')}<p>cd</p>`, [at(0, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfEmptyMiddleItem', `${ol('ab', '', 'ef')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceTwiceFromMiddleItem', `${ol('ab', 'cd', 'ef')}<p></p>`, [at(1, 0), key('Backspace'), key('Backspace')]),
    edit('list/backspaceAtStartOfFirstItemAfterHeading', `<h2>q</h2>${ul('ab')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfFirstItemAfterList', `${ul('a')}${ol('b', 'c')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfFirstItemAfterSameKindList', `${ul('a')}${ul('b')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfParagraphAfterList', `${ul('ab')}<p>cd</p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfEmptyParagraphAfterList', `${ul('ab')}<p></p><p>z</p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfHeadingAfterList', `${ul('ab')}<h2>cd</h2><p></p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfParagraphAfterEmptyItem', `${ul('')}<p>cd</p>`, [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfHeadingAfterEmptyItem', `${ul('a', '')}<h2>cd</h2><p></p>`, [at(2, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfHeadingAfterEmptyParagraph', '<p></p><h2>cd</h2><p></p>', [at(1, 0), key('Backspace')]),
    edit('list/backspaceAtStartOfParagraphAfterEmptyHeading', '<h2></h2><p>cd</p>', [at(1, 0), key('Backspace')]),
    edit('list/backspaceAfterHardBreakInItem', `${ul('a<br>b')}<p></p>`, [at(0, 2), key('Backspace')]),

    // Forward delete
    edit('list/deleteInsideItem', `${ol('abc')}<p></p>`, [at(0, 1), key('Delete')]),
    edit('list/deleteAtEndOfItem', `${ol('ab', 'cd')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfEmptyItem', `${ol('', 'cd')}<p></p>`, [at(0, 0), key('Delete')]),
    edit('list/deleteAtEndOfEmptyMiddleItem', `${ul('a', '', 'b')}<p></p>`, [at(1, 0), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeParagraph', `${ol('ab')}<p>cd</p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeEmptyParagraph', `${ol('ab')}<p></p><p>z</p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeParagraphWithBreak', `${ul('ab')}<p>c<br>d</p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemJoinsTheNextList', `${ol('ab')}<p>cd</p>${ol('ef')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemKeepsOtherKindApart', `${ul('ab')}<p>cd</p>${ol('ef')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeHeading', `${ol('ab')}<h2>cd</h2><p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeEmptyHeading', `${ul('ab')}<h2></h2><p>z</p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteInEmptyLastItemMovesTheCaret', `${ul('a', '')}<p>cd</p>`, [at(1, 0), key('Delete')]),
    edit('list/deleteInEmptyOnlyItemMovesTheCaret', `${ul('')}<p>cd</p>`, [at(0, 0), key('Delete')]),
    edit('list/deleteAtEndOfLastItemBeforeAnotherList', `${ul('ab')}${ol('cd', 'ef')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfParagraphBeforeList', `<p>ab</p>${ul('cd', 'ef')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfBoldParagraphBeforeList', `<p><strong>ab</strong></p>${ul('cd')}<p></p>`, [at(0, 2), key('Delete')]),
    edit('list/deleteAtEndOfHeadingBeforeList', `<h2>q</h2>${ul('a')}<p></p>`, [at(0, 1), key('Delete')]),
    edit('list/deleteAtEndOfParagraphBeforeEmptyItem', `<p>q</p>${ul('')}<p></p>`, [at(0, 1), key('Delete')]),
    edit('list/deleteInEmptyParagraphBeforeList', `<p>x</p><p></p>${ul('a', 'b')}<p></p>`, [at(1, 0), key('Delete')]),
    edit('list/deleteInEmptyHeadingBeforeList', `<h2></h2>${ul('a')}<p></p>`, [at(0, 0), key('Delete')]),
    edit('list/deleteInEmptyParagraphBeforeHeading', '<p></p><h2>cd</h2><p></p>', [at(0, 0), key('Delete')]),

    // A selection deleted
    edit('list/selectionAcrossItems', `${ol('abcd', 'efgh', 'ij')}<p></p>`, [select([0, 2], [1, 2]), key('Backspace')]),
    edit('list/selectionOverAWholeItem', `${ol('abcd', 'efgh', 'ij')}<p></p>`, [select([1, 0], [2, 0]), key('Backspace')]),
    edit('list/selectionFromItemIntoParagraph', `${ol('abcd', 'efgh')}<p>ijkl</p>`, [select([1, 2], [2, 2]), key('Backspace')]),
    edit('list/selectionFromItemIntoParagraphByDelete', `${ol('abcd', 'efgh')}<p>ijkl</p>`, [select([1, 2], [2, 2]), key('Delete')]),
    edit('list/selectionFromParagraphIntoList', `<p>abcd</p>${ol('efgh', 'ijkl')}<p></p>`, [select([0, 2], [1, 2]), key('Backspace')]),
    edit('list/selectionAcrossTwoLists', `${ul('abcd', 'efgh')}${ol('ijkl', 'mnop')}<p></p>`, [select([1, 2], [2, 2]), key('Backspace')]),
    edit('list/selectionAcrossTwoListsTypedOver', `${ul('abcd', 'efgh')}${ol('ijkl', 'mnop')}<p></p>`, [select([1, 2], [2, 2]), type('Z')]),
    edit('list/selectionToTheStartOfTheNextList', `${ul('ab')}${ol('cd', 'ef')}<p></p>`, [select([0, 1], [1, 0]), key('Backspace')]),
    edit('list/selectionFromTheEndOfAnItemToTheNext', `${ul('ab', 'cd')}<p></p>`, [select([0, 2], [1, 0]), key('Backspace')]),
    edit('list/selectionFromItemIntoHeading', `${ul('ab')}<h2>cd</h2><p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('list/selectionFromHeadingIntoList', `<h2>ab</h2>${ul('cd', 'ef')}<p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('list/selectionFromItemStartIntoParagraph', `<p>x</p>${ol('abcd')}<p>ef</p>`, [select([1, 0], [2, 1]), key('Backspace')]),
    edit('list/selectionFromItemStartIntoParagraphTypedOver', `<p>x</p>${ol('abcd')}<p>ef</p>`, [select([1, 0], [2, 1]), type('Q')]),
    edit('list/selectionFromItemStartIntoItem', `${ol('abcd', 'efgh')}<p></p>`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('list/selectionFromParagraphStartIntoItem', `<p>x</p><p>abcd</p>${ol('efgh')}<p></p>`, [select([1, 0], [2, 1]), key('Backspace')]),
    edit('list/selectionFromItemStartToTheNextListsItem', `${ul('ab')}${ol('cd', 'ef')}<p>yz</p>`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('list/selectionOverAWholeList', `<p>x</p>${ul('ab', 'cd')}<p>y</p>`, [select([1, 0], [2, 2]), key('Backspace')]),
    edit('list/selectionOverAWholeListByDelete', `<p>x</p>${ul('ab', 'cd')}<p>y</p>`, [select([1, 0], [2, 2]), key('Delete')]),
    edit('list/selectionOverAWholeListTypedOver', `<p>x</p>${ul('ab', 'cd')}<p>y</p>`, [select([1, 0], [2, 2]), type('Q')]),
    edit('list/selectionOverAWholeListAndMore', `<p>x</p>${ul('ab', 'cd')}<p>y</p>`, [select([0, 1], [3, 0]), key('Backspace')]),
    edit('list/selectionOverTwoWholeLists', `${ul('ab')}${ol('cd')}<p>yz</p>`, [select([0, 0], [1, 2]), key('Backspace')]),
    edit('list/selectionFromAWholeListIntoParagraph', `<p>x</p>${ul('ab', 'cd')}<p>yz</p>`, [select([1, 0], [3, 1]), key('Backspace')]),
    edit('list/selectionFromLaterItemStartIntoParagraph', `${ol('ab', 'cd')}<p>ef</p>`, [select([1, 0], [2, 1]), key('Backspace')]),
    edit('list/selectionFromParagraphStartToTheEndOfAList', `<p>ab</p>${ul('cd', 'ef')}<p>z</p>`, [select([0, 0], [2, 2]), key('Backspace')]),
    edit('list/selectionFromParagraphStartIntoTheLastItem', `<p>ab</p>${ul('cd', 'ef')}<p>z</p>`, [select([0, 0], [2, 1]), key('Backspace')]),
    edit('list/selectionOfEverythingFromAHeading', '<h1>ab</h1><p>cd</p>', [select([0, 0], [1, 2]), key('Backspace')], {
      stored: '<p></p>',
      why: 'The web keeps an empty heading, its TrailingNode adds a paragraph after it, and its clear-document rule then makes the heading a paragraph: two empty paragraphs. iOS leaves one, as it does for every other note emptied this way.',
      reason: 'trailingParagraph',
    }),
    edit('list/selectionOfEverything', `${ol('abcd')}<p>ef</p>`, [select([0, 0], [1, 2]), key('Backspace')]),
    edit('list/selectionOfEverythingTypedOver', `${ol('abcd')}<p>ef</p>`, [select([0, 0], [1, 2]), type('Q')]),

    // Shift-Tab and Tab
    edit('list/shiftTabInMiddleItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('list/shiftTabInFirstItem', `${ul('a', 'b')}<p></p>`, [at(0, 0), key('Shift-Tab')]),
    edit('list/shiftTabOverTwoItems', `${ul('a', 'b', 'c')}<p></p>`, [select([0, 0], [1, 1]), key('Shift-Tab')]),
    edit('list/shiftTabInParagraph', `${ul('a')}<p>b</p>`, [at(1, 0), key('Shift-Tab')]),
    edit('list/tabInFirstItem', `${ul('a', 'b')}<p></p>`, [at(0, 0), key('Tab')]),
    edit('list/tabInParagraph', '<p>ab</p>', [at(0, 1), key('Tab')]),
    edit('list/tabInSecondItem', `${ul('a', 'b')}<p></p>`, [at(1, 0), key('Tab')]),

    // List commands
    edit('list/bulletListOnParagraph', '<p>ab</p><p>cd</p>', [at(0, 1), command('bulletList')]),
    edit('list/orderedListOnParagraph', '<p>ab</p><p>cd</p>', [at(0, 1), command('orderedList')]),
    edit('list/bulletListOverTwoParagraphs', '<p>ab</p><p>cd</p><p>ef</p>', [select([0, 1], [1, 1]), command('bulletList')]),
    edit('list/bulletListOnHeading', '<h2>ab</h2><p>cd</p>', [at(0, 1), command('bulletList')]),
    edit('list/bulletListOverHeadingAndParagraph', '<h2>ab</h2><p>cd</p><p></p>', [select([0, 1], [1, 1]), command('bulletList')]),
    edit('list/bulletListOnEmptyNote', '<p></p>', [at(0, 0), command('bulletList')]),
    edit('list/bulletListOffMiddleItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('list/bulletListOffFirstItem', `${ul('a', 'b')}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('list/bulletListOffEveryItem', `${ul('a', 'b')}<p></p>`, [select([0, 0], [1, 1]), command('bulletList')]),
    edit('list/bulletListOffEmptyOnlyItem', `${ul('')}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('list/orderedListOnBulletItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), command('orderedList')]),
    edit('list/orderedListOverTwoBulletItems', `${ul('a', 'b', 'c')}<p></p>`, [select([0, 0], [1, 1]), command('orderedList')]),
    edit('list/orderedListOverTwoLists', `${ul('a')}${ol('b')}<p></p>`, [select([0, 0], [1, 1]), command('orderedList')]),
    edit('list/bulletListOverTwoLists', `${ul('a')}${ol('b')}<p></p>`, [select([0, 0], [1, 1]), command('bulletList')]),
    edit('list/bulletListJoinsTheListBefore', `${ul('a')}<p>b</p>`, [at(1, 0), command('bulletList')]),
    edit('list/bulletListJoinsTheListAfter', `<p>a</p>${ul('b')}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('list/bulletListJoinsBothLists', `${ul('a')}<p>b</p>${ul('c')}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('list/bulletListBesideOrderedListStaysApart', `${ol('a')}<p>b</p>`, [at(1, 0), command('bulletList')]),
    edit('list/orderedListJoinsTheListBefore', `${ol('a')}<p>b</p>`, [at(1, 0), command('orderedList')]),
    edit('list/orderedListOnHeadingAfterList', `${ol('a')}<h1>b</h1>`, [at(1, 0), command('orderedList')]),
    edit('list/bulletListOverItemAndParagraph', `${ul('a', 'b')}<p>c</p><p></p>`, [select([1, 0], [2, 1]), command('bulletList')]),
    edit('list/orderedListOverItemAndParagraph', `${ul('a', 'b')}<p>c</p><p></p>`, [select([1, 0], [2, 1]), command('orderedList')]),
    edit('list/bulletListOverParagraphAndItem', `<p>a</p>${ul('b', 'c')}<p></p>`, [select([0, 0], [1, 1]), command('bulletList')]),
    edit('list/orderedListOverParagraphAndItem', `<p>a</p>${ul('b', 'c')}<p></p>`, [select([0, 0], [1, 1]), command('orderedList')]),
    edit('list/paragraphCommandInItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), command('paragraph')]),
    edit('list/headingCommandInItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), command('heading1')]),
    edit('list/paragraphCommandOverTwoItems', `${ul('a', 'b', 'c')}<p></p>`, [select([0, 0], [1, 1]), command('paragraph')]),
    edit('list/headingCommandOverItemAndParagraph', `${ul('a', 'b')}<p>c</p>`, [select([1, 0], [2, 1]), command('heading2')]),
    edit('list/paragraphCommandOverParagraphAndItem', `<p>a</p>${ul('b')}<p></p>`, [select([0, 0], [1, 1]), command('paragraph')]),

    // Renumbering
    edit('list/returnInTheMiddleOfTwelve', `${ol(...Array.from({ length: 12 }, (_, i) => `Item ${i + 1}`))}<p></p>`, [at(5, 6), key('Enter'), type('new')]),
    edit('list/liftFromTheMiddleOfTwelve', `${ol(...Array.from({ length: 12 }, (_, i) => `Item ${i + 1}`))}<p></p>`, [at(5, 0), key('Backspace')]),
  ];
}

/**
 * Editing lists inside list items (178): what the web stores after each key and command
 * in a nested list. Every input is already a stored form. Places count textblocks in
 * document order, so a nested item is the textblock after its parent's.
 */
function nestedListEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const type = (text) => ({ type: text });
  const command = (name) => ({ command: name });
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const ul = (...items) => `<ul>${items.map((item) => (item.startsWith('<li>') ? item : li(item))).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => (item.startsWith('<li>') ? item : li(item))).join('')}</ol>`;
  return [
    // Tab
    edit('nested/tabInSecondItem', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), key('Tab')]),
    edit('nested/tabInSecondItemOfOrdered', `${ol('a', 'b', 'c')}<p></p>`, [at(1, 1), key('Tab')]),
    edit('nested/tabInLastItem', `${ul('a', 'b')}<p></p>`, [at(1, 1), key('Tab')]),
    edit('nested/tabJoinsTheSublistBefore', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(2, 0), key('Tab')]),
    edit('nested/tabBesideASublistOfTheOtherKind', `${ul(li('a', ol('b')), 'c')}<p></p>`, [at(2, 0), key('Tab')]),
    edit('nested/tabTakesTheChildren', `${ul('a', li('b', ul('c')))}<p></p>`, [at(1, 0), key('Tab')]),
    edit('nested/tabTwice', `${ul('a', 'b', 'c')}<p></p>`, [at(2, 0), key('Tab'), key('Tab')]),
    edit('nested/tabInFirstNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), key('Tab')]),
    edit('nested/tabInSecondNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(2, 0), key('Tab')]),
    edit('nested/tabOverTwoItems', `${ul('a', 'b', 'c')}<p></p>`, [select([1, 0], [2, 1]), key('Tab')]),
    edit('nested/tabOverFirstAndSecondItems', `${ul('a', 'b', 'c')}<p></p>`, [select([0, 0], [1, 1]), key('Tab')]),
    edit('nested/tabFromParagraphIntoList', `<p>q</p>${ul('a', 'b')}<p></p>`, [select([0, 0], [2, 1]), key('Tab')]),
    edit('nested/tabInOrderedInsideBullet', `${ul(li('a', ol('b', 'c')))}<p></p>`, [at(2, 0), key('Tab')]),

    // Shift-Tab
    edit('nested/shiftTabInOnlyNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('nested/shiftTabInFirstNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('nested/shiftTabInMiddleNestedItem', `${ul(li('a', ul('b', 'c', 'd')))}<p></p>`, [at(2, 0), key('Shift-Tab')]),
    edit('nested/shiftTabInLastNestedItem', `${ol(li('a', ol('b', 'c')), 'd')}<p></p>`, [at(2, 1), key('Shift-Tab')]),
    edit('nested/shiftTabInMixedNestedItem', `${ol(li('a', ul('b', 'c')), 'd')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('nested/shiftTabFromThirdLevel', `${ul(li('a', ul(li('b', ul('c')))))}<p></p>`, [at(2, 0), key('Shift-Tab')]),
    edit('nested/shiftTabTakesTheChildren', `${ul(li('a', ul(li('b', ul('c')))))}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('nested/shiftTabTopItemWithChildren', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(0, 0), key('Shift-Tab')]),
    edit('nested/shiftTabOverTwoNestedItems', `${ul(li('a', ul('b', 'c', 'd')))}<p></p>`, [select([1, 0], [2, 1]), key('Shift-Tab')]),
    edit('nested/shiftTabOverParentAndChild', `${ul(li('a', ul('b')), 'c')}<p></p>`, [select([0, 0], [1, 1]), key('Shift-Tab')]),
    edit('nested/tabThenShiftTab', `${ul('a', 'b', 'c')}<p></p>`, [at(1, 0), key('Tab'), key('Shift-Tab')]),

    // Return
    edit('nested/returnAtEndOfNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 1), key('Enter'), type('x')]),
    edit('nested/returnInsideNestedItem', `${ul(li('a', ul('bc')))}<p></p>`, [at(1, 1), key('Enter')]),
    edit('nested/returnAtEndOfParentItem', `${ul(li('a', ul('b')))}<p></p>`, [at(0, 1), key('Enter'), type('x')]),
    edit('nested/returnInsideParentItem', `${ul(li('ab', ul('c')))}<p></p>`, [at(0, 1), key('Enter')]),
    edit('nested/returnAtStartOfParentItem', `${ul(li('ab', ul('c')))}<p></p>`, [at(0, 0), key('Enter')]),
    edit('nested/returnInEmptyLastNestedItem', `${ul(li('a', ul('b', '')), 'c')}<p></p>`, [at(2, 0), key('Enter')]),
    edit('nested/returnInEmptyOnlyNestedItem', `${ol(li('a', ol('')), 'c')}<p></p>`, [at(1, 0), key('Enter')]),
    edit('nested/returnInEmptyMiddleNestedItem', `${ul(li('a', ul('b', '', 'd')))}<p></p>`, [at(2, 0), key('Enter')]),
    edit('nested/returnInEmptyFirstNestedItem', `${ul(li('a', ul('', 'c')))}<p></p>`, [at(1, 0), key('Enter')]),
    edit('nested/returnInEmptyThirdLevelItem', `${ul(li('a', ul(li('b', ul('')))))}<p></p>`, [at(2, 0), key('Enter')]),
    edit('nested/returnTwiceInNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 1), key('Enter'), key('Enter'), type('x')]),
    edit('nested/returnInEmptyNestedItemWithChildren', `${ul(li('a', ul(li('', ul('c')))))}<p></p>`, [at(1, 0), key('Enter')]),
    edit('nested/returnInEmptyParentItem', `${ul(li('', ul('b')))}<p></p>`, [at(0, 0), key('Enter')]),
    edit('nested/returnInTwelveNested', `${ul(li('a', ol(...Array.from({ length: 12 }, (_, i) => `Item ${i + 1}`))))}<p></p>`, [at(6, 6), key('Enter'), type('new')]),

    // Backspace
    edit('nested/backspaceAtStartOfOnlyNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfFirstNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfMiddleNestedItem', `${ul(li('a', ul('b', 'c', 'd')))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfNestedItemWithChildren', `${ul(li('a', ul(li('b', ul('c')), 'd')))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfSecondNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfEmptyNestedItem', `${ul(li('a', ul('b', '')))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfItemAfterNestedList', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfParentItem', `${ul(li('a', ul('b')))}<p></p>`, [at(0, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfSecondParentItem', `${ul('q', li('a', ul('b')))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfThirdLevelItem', `${ul(li('a', ul(li('b', ul('c')))))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('nested/backspaceAtStartOfParagraphAfterNested', `${ul(li('a', ul('b')))}<p>c</p>`, [at(2, 0), key('Backspace')]),

    // Delete
    edit('nested/deleteAtEndOfParentItem', `${ul(li('a', ul('b')))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('nested/deleteAtEndOfItemWithChildrenBeforeSibling', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 1), key('Delete')]),
    edit('nested/deleteAtEndOfEmptyNestedItem', `${ul(li('a', ul('', 'c')))}<p></p>`, [at(1, 0), key('Delete')]),
    edit('nested/deleteAtEndOfNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 1), key('Delete')]),
    edit('nested/deleteAtEndOfLastNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 1), key('Delete')]),
    edit('nested/deleteAtEndOfNestedItemBeforeParagraph', `${ul(li('a', ul('b')))}<p>c</p>`, [at(1, 1), key('Delete')]),

    // A selection deleted
    edit('nested/selectionAcrossLevels', `${ul(li('ab', ul('cd')), 'ef')}<p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('nested/selectionFromNestedToOuter', `${ul(li('ab', ul('cd')), 'ef')}<p></p>`, [select([1, 1], [2, 1]), key('Backspace')]),
    edit('nested/selectionOverANestedList', `${ul(li('ab', ul('cd', 'ef')), 'gh')}<p></p>`, [select([1, 0], [2, 2]), key('Backspace')]),
    edit('nested/selectionOverParentAndChildren', `${ul('q', li('ab', ul('cd')), 'ef')}<p></p>`, [select([1, 0], [2, 2]), key('Backspace')]),
    edit('nested/selectionOverTwoWholeMiddleItems', `${ul('ab', 'cd', 'ef', 'gh')}<p></p>`, [select([1, 0], [2, 2]), key('Backspace')]),
    edit('nested/selectionOverWholeNestedItemAndChild', `${ul(li('ab', ul(li('cd', ul('ef')), 'gh')))}<p></p>`, [select([1, 0], [2, 2]), key('Backspace')]),
    edit('nested/selectionTypedOver', `${ul(li('ab', ul('cd')), 'ef')}<p></p>`, [select([0, 1], [2, 1]), type('Z')]),

    // List commands
    edit('nested/orderedListOnNestedBulletItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), command('orderedList')]),
    edit('nested/bulletListOnNestedOrderedItem', `${ol(li('a', ol('b')), 'c')}<p></p>`, [at(1, 0), command('bulletList')]),
    // The list command joins the sublist it changes to a same-kind sublist before it,
    // with the outer list at the start of the note and after a paragraph.
    edit('nested/orderedListOnSecondSublistAtNoteStart', `${ul(li('a', ol('b'), ul('c')))}<p></p>`, [at(2, 0), command('orderedList')]),
    edit('nested/orderedListOnSecondSublistAfterParagraph', `<p>q</p>${ul(li('a', ol('b'), ul('c')))}<p></p>`, [at(3, 0), command('orderedList')]),
    edit('nested/bulletListOnSecondSublistAtNoteStart', `${ol(li('a', ul('b'), ol('c')))}<p></p>`, [at(2, 0), command('bulletList')]),
    edit('nested/bulletListOffNestedBulletItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('nested/bulletListOffOnlyNestedItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('nested/bulletListOffParentItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('nested/orderedListOnParentItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(0, 0), command('orderedList')]),
    edit('nested/orderedListOverParentAndChild', `${ul(li('a', ul('b')))}<p></p>`, [select([0, 0], [1, 1]), command('orderedList')]),
    edit('nested/paragraphCommandInNestedItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), command('paragraph')]),
    edit('nested/headingCommandInNestedItem', `${ul(li('a', ul('b')))}<p></p>`, [at(1, 0), command('heading2')]),
    edit('nested/paragraphCommandInParentItem', `${ul(li('a', ul('b')))}<p></p>`, [at(0, 0), command('paragraph')]),
    edit('nested/headingCommandInParentItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(0, 0), command('heading1')]),
    edit('nested/paragraphCommandInNestedParentItem', `${ul(li('a', ul(li('b', ul('c')))))}<p></p>`, [at(1, 0), command('paragraph')]),
    edit('nested/paragraphCommandInLastNestedItemBeforeOuterItem', `${ul(li('a', ul('b')), 'c')}<p></p>`, [at(1, 0), command('paragraph')]),
    edit('nested/bulletListOverParagraphAndNestedList', `<p>q</p>${ul(li('a', ol('b')))}<p></p>`, [select([0, 0], [2, 1]), command('bulletList')]),

    // Paste into a nested item
    edit('nested/pasteParagraphsIntoNestedItem', `${ul(li('a', ul('bc')))}<p></p>`, [at(1, 1), { pasteHTML: '<p>x</p><p>y</p>' }]),
    edit('nested/pasteListIntoNestedItem', `${ul(li('a', ul('bc')))}<p></p>`, [at(1, 1), { pasteHTML: '<ul><li>x</li><li>y</li></ul>' }]),
    edit('nested/pasteTextLinesIntoNestedItem', `${ol(li('a', ol('bc')))}<p></p>`, [at(1, 2), { pasteText: 'x\ny' }]),
  ];
}

/** Task items in the stored form, for the checklist cases (178-2). */
const taskItem = (checked, text, ...lists) => `<li data-checked="${checked}" data-type="taskItem"><label><input type="checkbox"${checked ? ' checked=""' : ''} disabled=""><span></span></label><div><p>${text}</p>${lists.join('')}</div></li>`;
/** An open item: a string, or an item already written. */
const openItem = (item) => (item.startsWith('<li') ? item : taskItem(false, item));
const taskList = (...items) => `<ul data-type="taskList">${items.map(openItem).join('')}</ul>`;
const doneItem = (text, ...lists) => taskItem(true, text, ...lists);

/** Checklists (178-2): task lists the editor opens, and the ones it still refuses. */
function checklists() {
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const ul = (...items) => `<ul>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ol>`;
  // As Tiptap's own HTML input: no label, no div. The editor writes the stored form.
  const t = (checked, text, ...lists) => `<li data-type="taskItem" data-checked="${checked}"><p>${text}</p>${lists.join('')}</li>`;
  const tl = (...items) => `<ul data-type="taskList">${items.join('')}</ul>`;
  return [
    editor('checklist/flat', `${tl(t(false, 'a'), t(true, 'b'), t(false, 'c'))}<p></p>`, 'editable'),
    editor('checklist/allTicked', `${tl(t(true, 'a'), t(true, 'b'))}<p></p>`, 'editable'),
    editor('checklist/afterParagraph', `<p>q</p>${tl(t(false, 'a'))}<p>r</p>`, 'editable'),
    editor('checklist/twoChecklists', `${tl(t(false, 'a'))}<p>q</p>${tl(t(true, 'b'))}<p></p>`, 'editable'),
    editor('checklist/besideBulletList', `${tl(t(false, 'a'))}${ul('b')}${tl(t(true, 'c'))}<p></p>`, 'editable'),
    editor('checklist/emptyItems', `${tl(t(false, ''), t(true, ''))}<p></p>`, 'editable'),
    editor('checklist/endsInChecklist', `<p>q</p>${tl(t(false, 'a'), t(true, 'b'))}`, 'editable'),
    editor('checklist/endsInEmptyTickedItem', `${tl(t(false, 'a'), t(true, ''))}`, 'editable'),
    editor('checklist/marksAndBreaks', `${tl(t(true, '<strong>a</strong> b<br><em>c</em>'))}<p></p>`, 'editable'),
    editor('checklist/spaces', `${tl(t(false, 'a&nbsp; b&nbsp;'))}<p></p>`, 'editable'),
    editor('checklist/taskInTask', `${tl(t(false, 'a', tl(t(true, 'b'), t(false, 'c'))), t(true, 'd'))}<p></p>`, 'editable'),
    editor('checklist/threeLevels', `${tl(t(false, 'a', tl(t(false, 'b', tl(t(true, 'c'))))))}<p></p>`, 'editable'),
    editor('checklist/bulletInTask', `${tl(t(true, 'a', ul('b', 'c')))}<p></p>`, 'editable'),
    editor('checklist/orderedInTask', `${tl(t(false, 'a', ol('b')))}<p></p>`, 'editable'),
    editor('checklist/taskInBullet', `${ul(li('a', tl(t(true, 'b'))))}<p></p>`, 'editable'),
    editor('checklist/mixedThreeLevels', `${ol(li('a', tl(t(false, 'b', ul(li('c', tl(t(true, 'd'))))))))}<p></p>`, 'editable'),
    editor('checklist/twoListsInOneTaskItem', `${tl(t(false, 'a', tl(t(true, 'b')), ul('c')))}<p></p>`, 'editable'),
    editor('checklist/endsInNestedTaskItem', `${tl(t(false, 'a', tl(t(true, ''))))}`, 'editable'),
    // Note-start cases: a task sublist as the first thing in the first item. The editor
    // fills the item with an empty paragraph first.
    editor('checklist/itemStartsWithTaskListByEditor', `${tl('<li data-type="taskItem" data-checked="false"><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>b</p></li></ul></li>')}<p></p>`, 'editable'),
    editor('checklist/bulletItemStartsWithTaskListByEditor', `<ul><li>${tl(t(false, 'b'))}</li></ul><p></p>`, 'editable'),
    imported('checklist/itemStartsWithTaskList', `${taskList(taskItem(false, 'a').replace('<p>a</p>', taskList(doneItem('b'))))}<p></p>`, 'listItemContent'),
    imported('checklist/bulletItemStartsWithTaskList', `<ul><li>${taskList('b')}</li></ul><p></p>`, 'listItemContent'),

    // Still read-only: a checklist does not open a note that holds anything else outside
    // the subset (item 171), and a task item holds what a list item holds.
    editor('checklist/withLink', `${tl(t(false, 'a'))}<p><a href="https://example.com">l</a></p>`, 'editable'),
    editor('checklist/withQuote', `${tl(t(false, 'a'))}<blockquote><p>q</p></blockquote><p></p>`, 'editable'),
    editor('checklist/withCodeBlock', `${tl(t(false, 'a'))}<pre><code>c</code></pre><p></p>`, 'editable'),
    editor('checklist/withUnderline', `${tl(t(false, 'a'))}<p><u>u</u></p>`, 'editable'),
    editor('checklist/withAlignedParagraph', `${tl(t(false, 'a'))}<p style="text-align: center;">c</p>`, 'editable'),
    editor('checklist/withTwoParagraphItem', `${tl(t(false, 'a'))}${ul('<li><p>b</p><p>c</p></li>')}<p></p>`, 'editable'),
    editor('checklist/linkInTaskItem', `${tl(t(false, '<a href="https://example.com">a</a>'))}<p></p>`, 'editable'),
    editor('checklist/codeInTaskItem', `${tl(t(true, '<code>a</code>'))}<p></p>`, 'editable'),
    editor('checklist/highlightInTaskItem', `${tl(t(false, '<mark>a</mark>'))}<p></p>`, 'editable'),
    editor('checklist/strikeInTaskItem', `${tl(t(true, '<s>a</s>'))}<p></p>`, 'editable'),
    editor('checklist/alignedTaskItem', `${tl('<li data-type="taskItem" data-checked="false"><p style="text-align: right;">a</p></li>')}<p></p>`, 'editable'),
    editor('checklist/twoParagraphsInTaskItem', `${tl('<li data-type="taskItem" data-checked="false"><p>a</p><p>b</p></li>')}<p></p>`, 'editable'),
    editor('checklist/paragraphAfterTaskSublist', `${tl(t(false, 'a', tl(t(false, 'b'))).replace('</p></li></ul></li>', '</p></li></ul><p>c</p></li>'))}<p></p>`, 'editable'),
    editor('checklist/quoteInTaskItem', `${tl('<li data-type="taskItem" data-checked="false"><p>a</p><blockquote><p>q</p></blockquote></li>')}<p></p>`, 'editable'),
    editor('checklist/codeBlockInNestedTaskItem', `${tl(t(false, 'a', tl('<li data-type="taskItem" data-checked="true"><p>b</p><pre><code>c</code></pre></li>')))}<p></p>`, 'editable'),
    editor('checklist/linkInTaskItemInBullet', `${ul(li('a', tl(t(false, '<a href="https://example.com">b</a>'))))}<p></p>`, 'editable'),
    // What only an import or a hand-written note holds. The gate refuses, never repairs.
    imported('checklist/emptyTaskList', '<ul data-type="taskList"></ul><p></p>', 'emptyList'),
    imported('checklist/noCheckbox', `${tl(t(false, 'a'))}<p></p>`, 'notStoredForm'),
    imported('checklist/emptyDataChecked', taskList('a').replace('data-checked="false"', 'data-checked=""') + '<p></p>', 'notStoredForm'),
    imported('checklist/boxDisagreesWithItem', taskList('a').replace('type="checkbox"', 'type="checkbox" checked=""') + '<p></p>', 'notStoredForm'),
    imported('checklist/extraAttributeOnTaskItem', taskList('a').replace('<li data-checked', '<li checked="" data-checked') + '<p></p>', 'attribute'),
    imported('checklist/extraAttributeOnTaskList', taskList('a').replace('<ul data-type="taskList">', '<ul data-type="taskList" data-checked="true">') + '<p></p>', 'attribute'),
    imported('checklist/bulletItemInTaskList', '<ul data-type="taskList"><li><p>a</p></li></ul><p></p>', 'notStoredForm'),
    imported('checklist/newlineBetweenTaskItems', `<ul data-type="taskList">${taskItem(false, 'a')}\n${taskItem(true, 'b')}</ul><p></p>`, 'notStoredForm'),
  ];
}

/**
 * Keys in task items (178-2): Return, Backspace, Delete, Tab and Shift-Tab, and the
 * bullet and numbered list buttons on a checklist. Plain `edit` cases, so the contract
 * test replays each one in the real editor too.
 */
function checklistKeyEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const type = (text) => ({ type: text });
  const command = (name) => ({ command: name });
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const ul = (...items) => `<ul>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ol>`;
  const tl = taskList;
  const done = doneItem;
  const open = (text, ...lists) => taskItem(false, text, ...lists);
  return [
    // Return
    edit('checklist/returnAtEndOfItem', `${tl('a', 'b')}<p></p>`, [at(0, 1), key('Enter'), type('x')]),
    edit('checklist/returnAtEndOfTickedItem', `${tl(done('a'), 'b')}<p></p>`, [at(0, 1), key('Enter'), type('x')]),
    edit('checklist/returnInsideTickedItem', `${tl(done('ab'))}<p></p>`, [at(0, 1), key('Enter')]),
    edit('checklist/returnAtStartOfTickedItem', `${tl(done('ab'))}<p></p>`, [at(0, 0), key('Enter')]),
    edit('checklist/returnInEmptyLastItem', `${tl('a', '')}<p></p>`, [at(1, 0), key('Enter')]),
    edit('checklist/returnInEmptyTickedLastItem', `${tl('a', done(''))}<p></p>`, [at(1, 0), key('Enter')]),
    edit('checklist/returnInEmptyMiddleItem', `${tl('a', '', done('c'))}<p></p>`, [at(1, 0), key('Enter')]),
    edit('checklist/returnInEmptyOnlyItem', `<p>q</p>${tl('')}<p></p>`, [at(1, 0), key('Enter')]),
    edit('checklist/returnAtEndOfItemWithChildren', `${tl(done('a', tl('b')))}<p></p>`, [at(0, 1), key('Enter'), type('x')]),
    edit('checklist/returnAtEndOfNestedItem', `${tl(open('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 1), key('Enter'), type('x')]),
    edit('checklist/returnInEmptyLastNestedItem', `${tl(open('a', tl('b', '')), 'c')}<p></p>`, [at(2, 0), key('Enter')]),
    edit('checklist/returnInEmptyTickedLastNestedItem', `${tl(open('a', tl('b', done(''))), 'c')}<p></p>`, [at(2, 0), key('Enter')]),
    edit('checklist/returnInTaskItemInBullet', `${ul(li('a', tl(done('b'))))}<p></p>`, [at(1, 1), key('Enter'), type('x')]),
    edit('checklist/returnInEmptyTaskItemInBullet', `${ul(li('a', tl('b', '')))}<p></p>`, [at(2, 0), key('Enter')]),
    edit('checklist/returnInBulletItemInTask', `${tl(done('a', ul('b')))}<p></p>`, [at(1, 1), key('Enter'), type('x')]),
    edit('checklist/returnInEmptyBulletItemInTask', `${tl(open('a', ul('b', '')))}<p></p>`, [at(2, 0), key('Enter')]),
    edit('checklist/returnOverSelectionInTwoItems', `${tl(done('ab'), 'cd')}<p></p>`, [select([0, 1], [1, 1]), key('Enter')]),

    // Backspace
    edit('checklist/backspaceAtStartOfFirstItem', `${tl(done('a'), 'b')}<p></p>`, [at(0, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfMiddleItem', `${tl('a', done('b'), 'c')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfLastItem', `${tl('a', done('b'))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfItemAfterParagraph', `<p>q</p>${tl(done('a'))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfEmptyItem', `${tl('a', '')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfNestedItem', `${tl(open('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfSecondNestedItem', `${tl(open('a', tl('b', done('c'))))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfItemWithChildren', `${tl('q', open('a', tl('b')))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfItemAfterNestedList', `${tl(open('a', tl('b')), done('c'))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfParagraphAfterChecklist', `${tl(done('a'))}<p>b</p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfTaskItemInBullet', `${ul(li('a', tl(done('b'))))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfBulletItemInTask', `${tl(done('a', ul('b')))}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfItemAfterBulletList', `${ul('a')}${tl('b')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfBulletItemAfterChecklist', `${tl('a')}${ul('b')}<p></p>`, [at(1, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfTaskItemAfterNestedBullet', `${tl(open('a', ul('b')), done('c'))}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfBulletItemAfterNestedTask', `${ul(li('a', tl('b')), 'c')}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('checklist/backspaceAtStartOfOrderedItemAfterNestedChecklist', `${tl(open('a', tl(done('b'))))}${ol('c', 'd')}<p></p>`, [at(2, 0), key('Backspace')]),
    edit('checklist/backspaceOverSelectionInTwoItems', `${tl('ab', done('cd'))}<p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('checklist/backspaceFromBulletItemIntoChecklist', `${ul('ab')}${tl('cd', done('ef'))}<p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('checklist/backspaceFromChecklistIntoBulletItem', `${tl(done('ab'))}${ul('cd', 'ef')}<p></p>`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('checklist/backspaceOverWholeChecklist', `<p>q</p>${tl('ab', done('cd'))}<p>r</p>`, [select([1, 0], [2, 2]), key('Backspace')]),

    // Delete
    edit('checklist/deleteAtEndOfItem', `${tl('a', done('b'))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfLastItemBeforeParagraph', `${tl(done('a'))}<p>b</p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfParagraphBeforeChecklist', `<p>q</p>${tl(done('a'))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfItemBeforeBulletList', `${tl('a')}${ul('b')}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfBulletItemBeforeChecklist', `${ul('a')}${tl(done('b'))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfNestedItem', `${tl(open('a', tl('b', done('c'))))}<p></p>`, [at(1, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfLastNestedItem', `${tl(open('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfTaskItemBeforeBulletSublist', `${tl(open('a', ul('b')))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfBulletItemBeforeTaskSublist', `${ul(li('a', tl(done('b'))))}<p></p>`, [at(0, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfNestedBulletItemBeforeTaskItem', `${tl(open('a', ul('b')), done('c'))}<p></p>`, [at(1, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfNestedTaskItemBeforeBulletItem', `${ul(li('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 1), key('Delete')]),
    edit('checklist/deleteAtEndOfParentItem', `${tl(open('a', tl(done('b'))))}<p></p>`, [at(0, 1), key('Delete')]),

    // Tab
    edit('checklist/tabInSecondItem', `${tl('a', done('b'), 'c')}<p></p>`, [at(1, 0), key('Tab')]),
    edit('checklist/tabInFirstItem', `${tl('a', 'b')}<p></p>`, [at(0, 0), key('Tab')]),
    edit('checklist/tabInLastItem', `${tl(done('a'), 'b')}<p></p>`, [at(1, 1), key('Tab')]),
    edit('checklist/tabJoinsTheTaskSublistBefore', `${tl(open('a', tl('b')), done('c'))}<p></p>`, [at(2, 0), key('Tab')]),
    edit('checklist/tabBesideABulletSublist', `${tl(open('a', ul('b')), 'c')}<p></p>`, [at(2, 0), key('Tab')]),
    edit('checklist/tabTakesTheChildren', `${tl('a', open('b', tl(done('c'))))}<p></p>`, [at(1, 0), key('Tab')]),
    edit('checklist/tabTwice', `${tl('a', 'b', 'c')}<p></p>`, [at(2, 0), key('Tab'), key('Tab')]),
    edit('checklist/tabOverTwoItems', `${tl('a', done('b'), 'c')}<p></p>`, [select([1, 0], [2, 1]), key('Tab')]),
    edit('checklist/tabInTaskItemInBullet', `${ul(li('a', tl('b', done('c'))))}<p></p>`, [at(2, 0), key('Tab')]),
    edit('checklist/tabInBulletItemInTask', `${tl(open('a', ul('b', 'c')))}<p></p>`, [at(2, 0), key('Tab')]),
    edit('checklist/tabInFirstTaskItemInBullet', `${ul('q', li('a', tl('b')))}<p></p>`, [at(2, 0), key('Tab')]),
    edit('checklist/tabInFirstBulletItemInTask', `${tl('q', open('a', ul('b')))}<p></p>`, [at(2, 0), key('Tab')]),
    // Tiptap runs the task item's Tab before the list item's: in a bullet item nested in a
    // task item, Tab nests the task item when it can.
    edit('checklist/tabInSecondBulletItemInSecondTaskItem', `${tl('q', open('a', ul('b', 'c')))}<p></p>`, [at(3, 0), key('Tab')]),
    edit('checklist/tabInParagraphAfterChecklist', `${tl('a')}<p>b</p><p></p>`, [at(1, 0), key('Tab')]),
    edit('checklist/deleteAtEndOfEmptyItemBeforeBulletList', `${tl('a', '')}${ul('b')}<p></p>`, [at(1, 0), key('Delete')]),
    edit('checklist/tabInBulletItemAfterTaskSublist', `${ul(li('a', tl('b')), 'c')}<p></p>`, [at(2, 0), key('Tab')]),

    // Shift-Tab
    edit('checklist/shiftTabInTopItem', `${tl('a', done('b'), 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInOnlyNestedItem', `${tl(open('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInFirstNestedItem', `${tl(open('a', tl('b', done('c'))))}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInMiddleNestedItem', `${tl(open('a', tl('b', done('c'), 'd')))}<p></p>`, [at(2, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabTakesTheChildren', `${tl(open('a', tl(open('b', tl(done('c'))))))}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInTaskItemInBullet', `${ul(li('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInBulletItemInTask', `${tl(done('a', ul('b')), 'c')}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabInTaskItemInOrdered', `${ol(li('a', tl('b', done('c'))))}<p></p>`, [at(1, 0), key('Shift-Tab')]),
    edit('checklist/shiftTabOverTwoNestedItems', `${tl(open('a', tl('b', done('c'), 'd')))}<p></p>`, [select([1, 0], [2, 1]), key('Shift-Tab')]),

    // The bullet and numbered list buttons on a checklist
    edit('checklist/bulletListOnChecklist', `${tl(done('a'), 'b')}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('checklist/orderedListOnChecklist', `${tl('a', done('b'))}<p></p>`, [at(1, 0), command('orderedList')]),
    edit('checklist/bulletListOnChecklistWithSublists', `${tl(open('a', tl(done('b')), ol('c')))}<p></p>`, [at(0, 0), command('bulletList')]),
    edit('checklist/bulletListOnNestedTaskItem', `${tl(open('a', tl(done('b'), 'c')))}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('checklist/bulletListOnTaskItemInBullet', `${ul(li('a', tl(done('b'))))}<p></p>`, [at(1, 0), command('bulletList')]),
    edit('checklist/bulletListOnChecklistAfterBulletList', `${ul('q')}${tl(done('a'))}<p></p>`, [at(1, 0), command('bulletList')]),
    // From a list into a paragraph, the web clears the blocks out of their lists before
    // it wraps them, so the result is flat.
    edit('checklist/bulletListOverListParagraphAndList', `${ul('a')}<p>q</p>${ol('b')}<p></p>`, [select([0, 0], [2, 1]), command('bulletList')]),
    edit('checklist/bulletListOverChecklistAndParagraph', `${tl(done('a'))}<p>q</p>`, [select([0, 0], [1, 1]), command('bulletList')]),
    edit('checklist/paragraphCommandInTaskItem', `${tl('a', done('b'), 'c')}<p></p>`, [at(1, 0), command('paragraph')]),
    edit('checklist/headingCommandInTaskItem', `${tl(done('a'))}<p></p>`, [at(0, 0), command('heading2')]),
  ];
}

/**
 * The checklist button and a tap on a box (178-2). The shared pipeline's `runEditSteps`
 * has no step for either, so the script runs these two on the same headless editor
 * (`runChecklistEdit` below) and leaves every other step to it: `{ command: 'taskList' }`
 * runs `toggleTaskList()` as the toolbar does, and `{ check: n }` ticks or unticks the
 * task item whose paragraph is textblock n, as the box's node view does. The contract
 * test (`src/components/noteHtmlContract.test.tsx`) replays them in the real editor, where
 * `runEditSteps` clicks the box itself, so this copy of the handler cannot drift.
 */
function checklistCommandEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const checklist = { command: 'taskList' };
  const tick = (block) => ({ check: block });
  const type = (text) => ({ type: text });
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const ul = (...items) => `<ul>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => (item.startsWith('<li') ? item : li(item))).join('')}</ol>`;
  const tl = taskList;
  const done = doneItem;
  const open = (text, ...lists) => taskItem(false, text, ...lists);
  const listEdit = (name, input, steps, ios) => ({ ...edit(name, input, steps, ios), source: 'checklistEdit' });
  return [
    // Ticking
    listEdit('checklist/tickAnItem', `${tl('a', 'b')}<p></p>`, [at(1, 1), tick(0)]),
    listEdit('checklist/untickAnItem', `${tl(done('a'), 'b')}<p></p>`, [at(1, 0), tick(0)]),
    listEdit('checklist/tickTheItemWithTheCaret', `${tl('ab')}<p></p>`, [at(0, 1), tick(0)]),
    listEdit('checklist/tickWithASelection', `<p>qr</p>${tl('ab', 'cd')}<p></p>`, [select([0, 1], [2, 1]), tick(2)]),
    listEdit('checklist/tickANestedItem', `${tl(open('a', tl('b', done('c'))))}<p></p>`, [at(0, 0), tick(1)]),
    listEdit('checklist/tickTheParentOfTickedItems', `${tl(open('a', tl(done('b'))))}<p></p>`, [at(0, 0), tick(0)]),
    listEdit('checklist/tickATaskItemInBullet', `${ul(li('a', tl('b')))}<p></p>`, [at(0, 1), tick(1)]),
    listEdit('checklist/tickAnItemWithABulletSublist', `${tl(open('a', ul('b')))}<p></p>`, [at(1, 1), tick(0)]),
    listEdit('checklist/tickTwiceIsUnticked', `${tl('a')}<p></p>`, [at(0, 1), tick(0), tick(0)]),
    listEdit('checklist/tickInSecondChecklist', `${tl(done('a'), 'b')}<p>q</p>${tl('c', done('d'))}<p></p>`, [at(2, 0), tick(3)]),
    listEdit('checklist/tickAnEmptyItem', `${tl('a', '')}`, [at(0, 1), tick(1)]),
    listEdit('checklist/tickThenType', `${tl('ab')}<p></p>`, [at(0, 2), tick(0), type('c')]),

    // The checklist button
    listEdit('checklist/checklistOnParagraph', '<p>a</p><p></p>', [at(0, 0), checklist]),
    listEdit('checklist/checklistOnEmptyParagraph', '<p></p>', [at(0, 0), checklist]),
    listEdit('checklist/checklistOnTwoParagraphs', '<p>a</p><p>b</p><p></p>', [select([0, 0], [1, 1]), checklist]),
    listEdit('checklist/checklistOnHeading', '<h2>a</h2><p></p>', [at(0, 1), checklist]),
    listEdit('checklist/checklistOnParagraphAfterChecklist', `${tl(done('a'))}<p>b</p><p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOnParagraphBeforeChecklist', `<p>a</p>${tl(done('b'))}<p></p>`, [at(0, 0), checklist]),
    listEdit('checklist/checklistOnParagraphBetweenChecklists', `${tl('a')}<p>b</p>${tl(done('c'))}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOffChecklist', `${tl(done('a'), 'b')}<p></p>`, [at(0, 0), checklist]),
    listEdit('checklist/checklistOffMiddleItem', `${tl('a', done('b'), 'c')}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOffNestedItem', `${tl(open('a', tl(done('b'), 'c')))}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOffParentItem', `${tl(open('a', tl(done('b'))), 'c')}<p></p>`, [at(0, 0), checklist]),
    listEdit('checklist/checklistOffTaskItemInBullet', `${ul(li('a', tl(done('b'))), 'c')}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOnBulletList', `${ul('a', 'b')}<p></p>`, [at(0, 0), checklist]),
    listEdit('checklist/checklistOnOrderedList', `${ol('a', 'b')}<p></p>`, [at(1, 1), checklist]),
    listEdit('checklist/checklistOnBulletListWithSublists', `${ul(li('a', ol('b'), ul('c')))}<p></p>`, [at(0, 0), checklist]),
    listEdit('checklist/checklistOnNestedBulletItem', `${ul(li('a', ul('b', 'c')))}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOnNestedBulletItemInTask', `${tl(done('a', ul('b')))}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOnBulletListAfterChecklist', `${tl(done('a'))}${ul('b')}<p></p>`, [at(1, 0), checklist]),
    listEdit('checklist/checklistOnParagraphAndBulletList', `<p>q</p>${ul('a')}<p></p>`, [select([0, 0], [1, 1]), checklist]),
    listEdit('checklist/checklistOverParentAndChild', `${tl(open('a', tl(done('b'))))}<p></p>`, [select([0, 0], [1, 1]), checklist]),
    listEdit('checklist/checklistOverTwoLists', `${ul('a')}<p>q</p>${ol('b')}<p></p>`, [select([0, 0], [2, 1]), checklist]),
    listEdit('checklist/checklistOverListParagraphAndList', `${tl(open('a', tl('b')))}<p>q</p>${ol('c')}<p></p>`, [select([0, 0], [3, 1]), checklist]),
    listEdit('checklist/checklistThenType', '<p></p>', [at(0, 0), checklist, type('a')]),
  ];
}

/**
 * A list button over a selection that starts in a nested list and ends in a later outer
 * item, or the reverse. Tiptap's `toggleList` acts on the list the selection starts in
 * (`findParentNode` from `$from`), not on the list both ends share, so an outer item the
 * command does not target keeps its kind and its tick. Outer items are ticked where
 * they can be.
 */
function nestedSelectionEdits() {
  const select = (from, to) => ({ select: [from, to] });
  const li = (text, ...lists) => `<li><p>${text}</p>${lists.join('')}</li>`;
  const lists = {
    task: { name: 'Task', outer: (text, ...nested) => doneItem(text, ...nested), list: (...items) => taskList(...items), inner: () => taskList(doneItem('b'), 'c') },
    bullet: { name: 'Bullet', outer: li, list: (...items) => `<ul>${items.join('')}</ul>`, inner: () => `<ul>${li('b')}${li('c')}</ul>` },
    ordered: { name: 'Ordered', outer: li, list: (...items) => `<ol>${items.join('')}</ol>`, inner: () => `<ol>${li('b')}${li('c')}</ol>` },
  };
  const pairs = [['task', 'bullet'], ['task', 'ordered'], ['bullet', 'task'], ['task', 'task'], ['bullet', 'ordered'], ['ordered', 'bullet']];
  const commands = [['bulletList', 'bulletList'], ['orderedList', 'orderedList'], ['taskList', 'checklist']];
  const cases = [];
  for (const [outerKind, innerKind] of pairs) {
    const outer = lists[outerKind];
    const inner = lists[innerKind];
    // a, then b and c nested in it, then d: blocks 0 to 3.
    const input = `${outer.list(outer.outer('a', inner.inner()), outer.outer('d'))}<p></p>`;
    for (const [command, label] of commands) {
      for (const [direction, from, to] of [['FromNested', [1, 0], [3, 1]], ['FromOuter', [0, 0], [2, 1]]]) {
        const name = `checklist/${label}${direction}${inner.name}In${outer.name}`;
        const steps = [select(from, to), { command }];
        cases.push(command === 'taskList' ? { ...edit(name, input, steps), source: 'checklistEdit' } : edit(name, input, steps));
      }
    }
    // The neighbours: Tab and Shift-Tab over the same selections.
    for (const key of ['Tab', 'Shift-Tab']) {
      for (const [direction, from, to] of [['FromNested', [1, 0], [3, 1]], ['FromOuter', [0, 0], [2, 1]]]) {
        const name = `checklist/${key === 'Tab' ? 'tab' : 'shiftTab'}${direction}${inner.name}In${outer.name}`;
        cases.push(edit(name, input, [select(from, to), { key }]));
      }
    }
  }
  // A box tap with a selection from a nested list into an outer item changes only the
  // item tapped.
  const input = `${taskList(doneItem('a', taskList(doneItem('b'), 'c')), doneItem('d'))}<p></p>`;
  for (const block of [0, 1, 2, 3]) {
    cases.push({ ...edit(`checklist/tickItem${block}WithANestedSelection`, input, [select([1, 0], [3, 1]), { check: block }]), source: 'checklistEdit' });
  }
  return cases;
}

/** Runs a `checklistEdit` case: the checklist button and box taps here, the rest in the pipeline. */
function runChecklistEdit(pipeline, Editor, input, steps) {
  const editor = new Editor({ element: document.createElement('div'), extensions: pipeline.noteSchemaExtensions(), content: input });
  try {
    for (const step of steps) {
      if ('check' in step) {
        tickTaskItem(editor, step.check);
      } else if (step.command === 'taskList') {
        // The toolbar's command (`src/editor/editorCommands.tsx`).
        editor.chain().focus().toggleTaskList().run();
      } else {
        pipeline.runEditSteps(editor, [step]);
      }
    }
    const caret = pipeline.runEditSteps(editor, []);
    return { stored: pipeline.importStoredForm(editor.getHTML()), caret };
  } finally {
    editor.destroy();
  }
}

/** What the box's `change` handler in Tiptap's TaskItem node view does. */
function tickTaskItem(editor, block) {
  let index = 0;
  let itemPos = -1;
  editor.state.doc.descendants((node, pos) => {
    if (itemPos >= 0) return false;
    if (!node.isTextblock) return true;
    if (index === block) {
      const $pos = editor.state.doc.resolve(pos);
      assert.equal($pos.parent.type.name, 'taskItem', `textblock ${block} is not a task item's paragraph`);
      itemPos = $pos.before($pos.depth);
    }
    index += 1;
    return false;
  });
  assert.ok(itemPos >= 0, `no textblock ${block}`);
  const checked = !editor.state.doc.nodeAt(itemPos).attrs.checked;
  editor.chain().focus(undefined, { scrollIntoView: false }).command(({ tr }) => {
    tr.setNodeMarkup(itemPos, undefined, { ...tr.doc.nodeAt(itemPos).attrs, checked });
    return true;
  }).run();
}

/** Paste and drop (167-5): what the web stores after a paste, from HTML or plain text. */
function pasteEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const html = (text) => ({ pasteHTML: text });
  const text = (value) => ({ pasteText: value });
  const ul = (...items) => `<ul>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ul>`;
  const ol = (...items) => `<ol>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ol>`;
  const outsideSubset = (stored, why, caret) => ({ stored, ...(caret ? { caret } : {}), why, reason: 'outsideSubset' });
  return [
    // HTML: what v1 keeps
    edit('paste/htmlBoldAndItalic', '<p>ab</p>', [at(0, 1), html('<b>x</b> and <i>y</i>')]),
    edit('paste/htmlStrongAndEm', '<p>ab</p>', [at(0, 2), html('<p><strong>x</strong> <em>y</em> <strong><em>z</em></strong></p>')]),
    edit('paste/htmlParagraphsIntoTheMiddle', '<p>ab</p>', [at(0, 1), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlThreeParagraphsAtTheEnd', '<p>ab</p>', [at(0, 2), html('<p>one</p><p>two</p><p>three</p>')]),
    edit('paste/htmlHeadingIntoAParagraph', '<p>ab</p>', [at(0, 1), html('<h2>Title</h2><p>body</p>')]),
    edit('paste/htmlParagraphsIntoAHeading', '<h1>ab</h1><p></p>', [at(0, 1), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlInlineIntoAHeading', '<h2>ab</h2><p></p>', [at(0, 1), html('<b>x</b>')]),
    edit('paste/htmlListIntoAParagraph', '<p>ab</p>', [at(0, 1), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlListIntoAnEmptyParagraph', '<p>q</p><p></p>', [at(1, 0), html('<ol><li>x</li><li>y</li></ol>')]),
    edit('paste/htmlListIntoAListItem', `${ul('ab', 'cd')}<p></p>`, [at(0, 1), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlOrderedListIntoABulletItem', `${ul('ab')}<p></p>`, [at(0, 2), html('<ol><li>x</li><li>y</li></ol>')]),
    edit('paste/htmlParagraphsIntoAListItem', `${ul('ab')}<p></p>`, [at(0, 1), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlInlineIntoAListItem', `${ol('ab')}<p></p>`, [at(0, 1), html('<i>x</i>')]),
    edit('paste/htmlOverASelectionInAParagraph', '<p>abcd</p>', [select([0, 1], [0, 3]), html('<b>x</b>')]),
    edit('paste/htmlOverASelectionAcrossParagraphs', '<p>abcd</p><p>efgh</p>', [select([0, 2], [1, 2]), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlOverASelectionAcrossItems', `${ul('abcd', 'efgh')}<p></p>`, [select([0, 2], [1, 2]), html('x')]),
    edit('paste/htmlOverEverything', '<h1>ab</h1><p>cd</p>', [select([0, 0], [1, 2]), html('<p>x</p>')]),
    // Where the first pasted block keeps its own kind: at the start of a paragraph, or
    // into an empty one. A heading or list item the caret is in keeps its kind.
    edit('paste/htmlHeadingAtTheStartOfAParagraph', '<p>ab</p>', [at(0, 0), html('<h2>T</h2><p>x</p>')]),
    edit('paste/htmlHeadingIntoAnEmptyParagraph', '<p>q</p><p></p>', [at(1, 0), html('<h2>T</h2><p>x</p>')]),
    edit('paste/htmlOnlyAHeadingIntoAnEmptyParagraph', '<p>q</p><p></p>', [at(1, 0), html('<h2>T</h2>')]),
    edit('paste/htmlOnlyAHeadingAtTheStartOfAParagraph', '<p>ab</p>', [at(0, 0), html('<h3>T</h3>')]),
    edit('paste/htmlListAtTheStartOfAParagraph', '<p>ab</p>', [at(0, 0), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlListAtTheEndOfAParagraph', '<p>ab</p>', [at(0, 2), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlParagraphsIntoAnEmptyHeading', '<h1></h1><p>z</p>', [at(0, 0), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlParagraphsAtTheStartOfAHeading', '<h1>ab</h1><p></p>', [at(0, 0), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlHeadingIntoAHeading', '<h1>ab</h1><p></p>', [at(0, 1), html('<h2>T</h2><p>x</p>')]),
    edit('paste/htmlListIntoAnEmptyListItem', `${ul('a', '')}<p></p>`, [at(1, 0), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlListAtTheStartOfAListItem', `${ul('ab')}<p></p>`, [at(0, 0), html('<ol><li>x</li><li>y</li></ol>')]),
    edit('paste/htmlParagraphsAtTheStartOfAListItem', `${ul('ab')}<p></p>`, [at(0, 0), html('<p>one</p><p>two</p>')]),
    edit('paste/htmlHeadingIntoAListItem', `${ul('ab')}<p></p>`, [at(0, 1), html('<h2>T</h2><p>x</p>')]),
    edit('paste/htmlEmptyParagraphsInside', '<p>ab</p>', [at(0, 1), html('<p>one</p><p></p><p>two</p>')]),
    edit('paste/htmlOverEverythingWithAList', '<p>ab</p><p>cd</p>', [select([0, 0], [1, 2]), html('<ul><li>x</li><li>y</li></ul>')]),
    edit('paste/htmlStarsInHtml', '<p>ab</p>', [at(0, 1), html('<p>an *em* word</p>')]),
    edit('paste/htmlHardBreak', '<p>ab</p>', [at(0, 1), html('<p>x<br>y</p>')]),
    edit('paste/htmlHardBreakWithoutAParagraph', '<p>ab</p>', [at(0, 1), html('x<br>y')]),
    edit('paste/htmlTrailingHardBreakIsDropped', '<p>ab</p>', [at(0, 1), html('<p>x<br></p>')]),
    edit('paste/htmlWhitespaceCollapses', '<p>ab</p>', [at(0, 1), html('<p>  x \n   y  </p>')]),
    edit('paste/htmlHeadingFourIsAParagraph', '<p>ab</p>', [at(0, 2), html('<h4>deep</h4><h5>deeper</h5>')]),
    edit('paste/htmlDivsFromAWebPage', '<p>ab</p>', [at(0, 2), html('<div>one</div><div>two <span>three</span></div>')]),
    edit('paste/htmlPlainSpanIntoBold', '<p><strong>abcd</strong></p>', [at(0, 2), html('<span>x</span>')]),
    edit('paste/htmlWithMetaAndBodyFromSafari', '<p>ab</p>', [at(0, 1), html('<meta charset="utf-8"><span style="color: rgb(0, 0, 0);">x</span>')]),
    // HTML: styles that mean bold or italic, as Google Docs and Word write them
    edit('paste/htmlGoogleDocsWrapper', '<p>ab</p>', [at(0, 1), html('<b style="font-weight:normal;" id="docs-internal-guid-00000000"><span style="font-weight:700;">bold</span><span style="font-weight:400;"> plain</span></b>')]),
    edit('paste/htmlStyleItalic', '<p>ab</p>', [at(0, 1), html('<p class="MsoNormal"><span style="font-style:italic">it</span> <i style="font-style:normal">not</i></p>')]),
    edit('paste/htmlWeight400ClearsBold', '<p>ab</p>', [at(0, 1), html('<b>x<span style="font-weight:400">y</span></b>')]),
    edit('paste/htmlBoldStyleOnAParagraph', '<p>ab</p>', [at(0, 2), html('<p style="font-weight:bold">x</p><p>y</p>')]),
    edit('paste/htmlNonBreakingSpaces', '<p>ab</p>', [at(0, 1), html('<p>x&nbsp;&nbsp;y</p>')]),
    edit('paste/htmlInlineTrailingSpace', '<p>ab</p>', [at(0, 1), html('<span>x </span>')]),
    edit('paste/htmlListItemsWithoutAList', '<p>ab</p>', [at(0, 2), html('<li>x</li><li>y</li>')]),
    edit('paste/htmlListItemWithTwoParagraphs', '<p>ab</p>', [at(0, 2), html('<ul><li><p>x</p><p>y</p></li><li><p>z</p></li></ul>')]),
    edit('paste/htmlStyleBoldNumbers','<p>ab</p>', [at(0, 1), html('<span style="font-weight:600">six</span><span style="font-weight:bolder">er</span><span style="font-weight:300">light</span>')]),
    // HTML: what v1 leaves as text
    edit('paste/htmlFontsColoursAndSizes', '<p>ab</p>', [at(0, 1), html('<span style="font-family:Arial;color:red;font-size:20px;background:yellow">styled</span>')]),
    edit('paste/htmlScriptAndStyleLeaveNothing', '<p>ab</p>', [at(0, 1), html('<style>p { color: red }</style><script>alert(1)</script><p>ok</p>')]),
    edit('paste/htmlJavascriptLinkIsText', '<p>ab</p>', [at(0, 1), html('<a href="javascript:alert(1)">x</a>')]),
    edit('paste/htmlImageIsDropped', '<p>ab</p>', [at(0, 1), html('<p>x<img src="https://example.com/a.png" alt="pic">y</p>')]),
    edit('paste/htmlOnlyAnImage', '<p>ab</p>', [at(0, 1), html('<img src="https://example.com/a.png">')]),
    edit('paste/htmlTableBecomesParagraphs', '<p>ab</p>', [at(0, 2), html('<table><tr><td>c1</td><td>c2</td></tr><tr><td>c3</td><td>c4</td></tr></table>')]),
    edit('paste/htmlLink', '<p>ab</p>', [at(0, 1), html('<a href="https://example.com/">site</a>')]),
    edit('paste/htmlUnderlineStrikeCode', '<p>ab</p>', [at(0, 1), html('<u>u</u> <s>s</s> <code>c</code> <mark>m</mark>')]),
    // 171-1: the other spellings and styles of the four marks, and what code does to others.
    edit('paste/htmlDelStrikeAndDecorations', '<p>ab</p>', [at(0, 1), html('<del>d</del> <strike>k</strike> <span style="text-decoration: underline">u</span> <span style="text-decoration:line-through">s</span>')]),
    edit('paste/htmlHighlightColourDropped', '<p>ab</p>', [at(0, 1), html('<mark data-color="#ff0000" style="background-color: #ff0000">m</mark>')]),
    edit('paste/htmlBackgroundIsNotHighlight', '<p>ab</p>', [at(0, 1), html('<span style="background-color: yellow">n</span>')]),
    edit('paste/htmlMarksAroundAndInsideCode', '<p>ab</p>', [at(0, 1), html('<code><b>x</b></code> <b><code>y</code></b> <code><em>z</em></code>')]),
    edit('paste/htmlCodeBlockTextTakesNoMark', '<p>ab</p>', [at(0, 2), html('<pre><code><b>x</b> <u>y</u></code></pre>')]),
    edit('paste/htmlNestedMarksInSchemaOrder', '<p>ab</p>', [at(0, 1), html('<mark><u><s><em><b>x</b></em></s></u></mark>')]),
    edit('paste/htmlMarksIntoCode', '<p><code>abcd</code></p>', [at(0, 2), html('<b>x</b> <u>y</u>')]),
    edit('paste/htmlPasteRulesForEveryMark', '<p>ab</p>', [at(0, 2), html('<p> ==h== ~~s~~ *i* `c` **b**</p>')]),
    edit('paste/htmlBoldRuleRefusedByCode', '<p>ab</p>', [at(0, 2), html('<p> **b** **`c`**</p>')]),
    edit('paste/htmlRulesAroundCode', '<p>ab</p>', [at(0, 2), html('<p> `**x**` ==h==</p>')]),
    edit('paste/htmlRuleOnTwoParagraphsRefusedOnce', '<p>ab</p>', [at(0, 2), html('<p> ~~s~~</p><p><code>~~c~~</code> x</p>')]),
    edit('paste/htmlBlockquote', '<p>ab</p>', [at(0, 2), html('<blockquote><p>quoted</p></blockquote>')]),
    edit('paste/htmlCodeBlock', '<p>ab</p>', [at(0, 2), html('<pre><code>let x = 1</code></pre>')]),
    edit('paste/htmlHorizontalRule', '<p>ab</p>', [at(0, 2), html('<p>x</p><hr><p>y</p>')]),
    edit('paste/htmlNestedList', '<p>ab</p>', [at(0, 2), html('<ul><li>x<ul><li>y</li></ul></li></ul>')]),
    edit('paste/htmlTaskList', '<p>ab</p>', [at(0, 2), html('<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>done</p></li></ul>')]),
    edit('paste/htmlAlignedParagraph', '<p>ab</p>', [at(0, 2), html('<p style="text-align:center">x</p><p>y</p>')]),
    edit('paste/htmlOrderedListStart', '<p>ab</p>', [at(0, 2), html('<ol start="3"><li>x</li></ol>')]),
    // Plain text
    edit('paste/textOneLine', '<p>ab</p>', [at(0, 1), text('xyz')]),
    edit('paste/textLines', '<p>ab</p>', [at(0, 1), text('one\ntwo\n\nthree')]),
    edit('paste/textWindowsLineEnds', '<p>ab</p>', [at(0, 1), text('one\r\ntwo\rthree')]),
    edit('paste/textTrailingNewline', '<p>ab</p>', [at(0, 1), text('one\n')]),
    edit('paste/textIntoBold', '<p><strong>abcd</strong></p>', [at(0, 2), text('x\ny')]),
    edit('paste/textIntoAHeading', '<h2>ab</h2><p></p>', [at(0, 1), text('one\ntwo')]),
    edit('paste/textIntoAListItem', `${ul('ab')}<p></p>`, [at(0, 1), text('one\ntwo')]),
    edit('paste/textIntoATaskItem', '<ul data-type="taskList"><li data-checked="false" data-type="taskItem"><label><input type="checkbox" disabled=""><span></span></label><div><p>ab</p></div></li></ul><p></p>', [at(0, 1), text('one\ntwo')]),
    edit('paste/textIntoATickedTaskItem', '<ul data-type="taskList"><li data-checked="true" data-type="taskItem"><label><input type="checkbox" checked="" disabled=""><span></span></label><div><p>ab</p></div></li></ul><p></p>', [at(0, 1), text('one\ntwo')]),
    edit('paste/textIntoANumberedItem', '<ol><li><p>ab</p></li><li><p>c</p></li></ol><p></p>', [at(0, 1), text('one\ntwo')]),
    edit('paste/textOneLineIntoAListItem', `${ol('ab', 'cd')}<p></p>`, [at(1, 2), text('xy')]),
    edit('paste/textOverASelectionAcrossLists', `${ul('abcd')}${ol('efgh')}<p></p>`, [select([0, 2], [1, 2]), text('x')]),
    edit('paste/textUrl', '<p>ab</p>', [at(0, 1), text('https://example.com/page')]),
    edit('paste/textUrlOverASelection', '<p>abcd</p>', [select([0, 1], [0, 3]), text('https://example.com/')]),
    edit('paste/textSmartCharactersStayAsPasted', '<p>ab</p>', [at(0, 1), text('"quoted" -- it\'s ...')]),
    edit('paste/textTabsAndSpaces', '<p>ab</p>', [at(0, 1), text('a\tb  c')],
      outsideSubset('<p>aa b &nbsp;cb</p>', 'The web stores the tab and the two spaces as pasted, and collapses them to one space the next time the note opens. iOS stores a tab as a space and keeps both spaces, as it stores typed spaces.')),
    edit('paste/textSingleStarsAreItalic', '<p>ab</p>', [at(0, 1), text('an *em* word')]),
    edit('paste/textStarsAtTheStart', '<p>ab</p>', [at(0, 1), text('*x* y')]),
    edit('paste/textUnderscores', '<p>ab</p>', [at(0, 2), text(' a _b_ __c__ d')]),
    edit('paste/textStarsOnTwoLines', '<p>ab</p>', [at(0, 2), text(' *x*\n*y* z')]),
    edit('paste/textLinesIntoAnEmptyParagraph', '<p></p>', [at(0, 0), text('one\ntwo')]),
    edit('paste/textLinesAtTheStartOfAParagraph', '<p>ab</p>', [at(0, 0), text('one\ntwo')]),
    edit('paste/textLinesIntoAnEmptyHeading', '<h2></h2><p>z</p>', [at(0, 0), text('one\ntwo')]),
    edit('paste/textEntities', '<p>ab</p>', [at(0, 1), text('a < b & c > d')]),
    edit('paste/textUnicode', '<p>ab</p>', [at(0, 1), text('café café \u{1F469}‍\u{1F4BB}')]),
    // Plain text the web reads as Markdown
    edit('paste/markdownHeadingsListsAndMarks', '<p>ab</p>', [at(0, 2), text('# Title\n\n- one\n- two\n\n**bold** and *it*')]),
    edit('paste/markdownOrderedList', '<p></p>', [at(0, 0), text('1. one\n2. two')]),
    edit('paste/markdownHeadingThree', '<p>ab</p>', [at(0, 1), text('### Small')]),
    edit('paste/markdownLinkAndCode', '<p>ab</p>', [at(0, 1), text('see [site](https://example.com/) and `code`')]),
    edit('paste/markdownStrikeAndCode', '<p>ab</p>', [at(0, 2), text(' ~~gone~~ and `x`')]),
    edit('paste/textPasteRules', '<p>ab</p>', [at(0, 2), text(' ==h== *i* _j_ __k__')]),
    edit('paste/textIntoCode', '<p><code>abcd</code></p>', [at(0, 2), text('x y')]),
    edit('paste/textRuleIntoCodeIsRefused', '<p><code>abcd</code></p>', [at(0, 2), text(' ==h== ')]),
    edit('paste/textIntoHighlight', '<p><mark>abcd</mark></p>', [at(0, 2), text('x\ny')]),
    edit('paste/markdownQuoteAndRule', '<p>ab</p>', [at(0, 2), text('> quoted\n\n---\n\nafter')]),
    edit('paste/markdownTaskList', '<p>ab</p>', [at(0, 2), text('- [ ] todo\n- [x] done')]),
    edit('paste/markdownBoldIntoAListItem', `${ul('ab')}<p></p>`, [at(0, 1), text('**x**')]),
  ];
}

/** Typing with SmartTypography on, its default (167-5): quotes, dashes and the ellipsis. */
function typingEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const keys = (value) => ({ typeKeys: value });
  const key = (name) => ({ key: name });
  return [
    edit('typing/doubleQuotes', '<p></p>', [at(0, 0), keys('say "hi" now')]),
    edit('typing/singleQuotes', '<p></p>', [at(0, 0), keys("say 'hi' now")]),
    edit('typing/apostrophe', '<p></p>', [at(0, 0), keys("don't")]),
    edit('typing/quotesAfterBrackets', '<p></p>', [at(0, 0), keys('("a") [\'b\'] {"c"}')]),
    edit('typing/quoteAtTheStartOfAParagraph', '<p>x</p><p></p>', [at(1, 0), keys('"y"')]),
    edit('typing/quoteAfterAHardBreak', '<p>a<br>b</p>', [at(0, 2), keys('"')]),
    edit('typing/quoteAfterADigit', '<p></p>', [at(0, 0), keys('5\'10" tall')]),
    edit('typing/emDash', '<p></p>', [at(0, 0), keys('a--b')]),
    edit('typing/threeHyphens', '<p></p>', [at(0, 0), keys('a---b')]),
    edit('typing/ellipsis', '<p></p>', [at(0, 0), keys('wait...')]),
    edit('typing/fourDots', '<p></p>', [at(0, 0), keys('wait....')]),
    edit('typing/dotsAfterAnEllipsis', '<p></p>', [at(0, 0), keys('a......')]),
    edit('typing/backspaceUndoesAnEmDash', '<p></p>', [at(0, 0), keys('a--'), key('Backspace')]),
    edit('typing/backspaceUndoesAQuote', '<p></p>', [at(0, 0), keys('x "'), key('Backspace')]),
    edit('typing/backspaceTwiceAfterAnEllipsis', '<p></p>', [at(0, 0), keys('a...'), key('Backspace'), key('Backspace')]),
    edit('typing/backspaceAfterMoreTyping', '<p></p>', [at(0, 0), keys('a--b'), key('Backspace')]),
    edit('typing/inBold', '<p><strong>ab</strong></p>', [at(0, 2), keys(' "x"--')]),
    edit('typing/inAHeading', '<h2>ab</h2><p></p>', [at(0, 2), keys(' "x"')]),
    edit('typing/inAListItem', '<ul><li><p>ab</p></li></ul><p></p>', [at(0, 2), keys(" 'x'...")]),
    edit('typing/quoteOverASelection', '<p>abc</p>', [select([0, 1], [0, 2]), keys('"')]),
    edit('typing/dashesAcrossExistingText', '<p>a-</p>', [at(0, 2), keys('-')]),
    edit('typing/quoteAfterExistingSpace', '<p>a&nbsp;</p>', [at(0, 2), keys('"')]),
    // 171-1: Tiptap runs no input rule beside inline code.
    edit('typing/insideCodeStaysStraight', '<p><code>ab</code></p>', [at(0, 2), keys(' "x"--...')]),
    edit('typing/afterCodeTurnedOffStaysStraight', '<p><code>ab</code></p>', [at(0, 2), { mark: 'code' }, keys('"x')]),
    edit('typing/afterCodeThenASpace', '<p><code>ab</code></p>', [at(0, 2), { mark: 'code' }, keys(' "x"')]),
    edit('typing/beforeCodeAtTheStart', '<p><code>ab</code></p>', [at(0, 0), keys('"')]),
    edit('typing/codeChosenAfterPlainText', '<p>ab</p>', [at(0, 2), { mark: 'code' }, keys('"x"')]),
    edit('typing/inUnderlineAndHighlight', '<p><u>ab</u> <mark>cd</mark></p>', [at(0, 2), keys(' "x"'), at(0, 8), keys("--'y'")]),
  ];
}

/** Underline, strike, inline code and highlight (171-1): toggles, typing, keys. */
function markEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const type = (text) => ({ type: text });
  const mark = (name) => ({ mark: name });
  const ul = (...items) => `<ul>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ul>`;
  const cases = [];
  // Each of the four on a selection, and at a caret then typed.
  for (const name of ['underline', 'strike', 'code', 'highlight']) {
    cases.push(
      edit(`mark/${name}OnASelection`, '<p>abcd</p>', [select([0, 1], [0, 3]), mark(name)]),
      edit(`mark/${name}OffInsideIt`, `<p>${wrapOne(name, 'abcd')}</p>`, [select([0, 1], [0, 3]), mark(name)]),
      edit(`mark/${name}AtACaretThenType`, '<p>ab</p>', [at(0, 1), mark(name), type('x')]),
      edit(`mark/${name}TwiceAtACaretTypesPlain`, '<p>ab</p>', [at(0, 1), mark(name), mark(name), type('x')]),
      edit(`mark/${name}AtACaretThenTheCaretMoves`, '<p>abc</p>', [at(0, 1), mark(name), at(0, 2), type('x')]),
      edit(`mark/${name}AtACaretMovedAwayAndBack`, '<p>abc</p>', [at(0, 1), mark(name), at(0, 2), at(0, 1), type('x')]),
      edit(`mark/${name}TypeInside`, `<p>a${wrapOne(name, 'bc')}d</p>`, [at(0, 2), type('x')]),
      edit(`mark/${name}TypeAtItsEnd`, `<p>a${wrapOne(name, 'bc')}d</p>`, [at(0, 3), type('x')]),
      edit(`mark/${name}TypeAtItsStart`, `<p>a${wrapOne(name, 'bc')}d</p>`, [at(0, 1), type('x')]),
      edit(`mark/${name}TypeAtTheStartOfTheParagraph`, `<p>${wrapOne(name, 'ab')}c</p>`, [at(0, 0), type('x')]),
      edit(`mark/${name}TypeOverASelectionInIt`, `<p>a${wrapOne(name, 'bcd')}e</p>`, [select([0, 2], [0, 3]), type('x')]),
      edit(`mark/${name}EnterThenType`, `<p>${wrapOne(name, 'abcd')}</p>`, [at(0, 2), key('Enter'), type('x')]),
      edit(`mark/${name}EnterAtItsEndThenType`, `<p>a${wrapOne(name, 'bc')}</p>`, [at(0, 3), key('Enter'), type('x')]),
      edit(`mark/${name}BackspaceItAllThenType`, `<p>a${wrapOne(name, 'bc')}d</p>`, [select([0, 1], [0, 3]), key('Backspace'), type('x')]),
      edit(`mark/${name}TypeOverAllOfIt`, `<p>a${wrapOne(name, 'bc')}d</p>`, [select([0, 1], [0, 3]), type('x')]),
      edit(`mark/${name}TypeOverItFromBefore`, `<p>a${wrapOne(name, 'bc')}d</p>`, [select([0, 0], [0, 2]), type('x')]),
      edit(`mark/${name}BackspaceToTheEndThenType`, `<p>a${wrapOne(name, 'bc')}</p>`, [select([0, 2], [0, 3]), key('Backspace'), type('x')]),
      edit(`mark/${name}OverAHardBreak`, '<p>a<br>b</p>', [select([0, 0], [0, 3]), mark(name)]),
      edit(`mark/${name}AcrossParagraphs`, '<p>ab</p><p>cd</p>', [select([0, 1], [1, 1]), mark(name)]),
      edit(`mark/${name}AcrossListItems`, `${ul('ab', 'cd')}<p></p>`, [select([0, 1], [1, 1]), mark(name)]),
      edit(`mark/${name}InAHeading`, '<h2>ab</h2><p></p>', [select([0, 0], [0, 2]), mark(name)]),
    );
  }
  cases.push(
    // Over text where only part has the mark.
    edit('mark/strikeOverPartlyStruck', '<p>a<s>bc</s>d</p>', [select([0, 0], [0, 4]), mark('strike')]),
    edit('mark/underlineAllThenOff', '<p>abc</p>', [select([0, 0], [0, 3]), mark('underline'), mark('underline')]),
    // Code excludes every other mark: adding code drops them, and adding to code does nothing.
    edit('mark/codeOverBoldAndItalic', '<p><strong>ab</strong><em>cd</em></p>', [select([0, 0], [0, 4]), mark('code')]),
    edit('mark/codeOverAllFour', '<p><u>a</u><s>b</s><mark>c</mark>d</p>', [select([0, 0], [0, 4]), mark('code')]),
    edit('mark/boldOverCodeAndText', '<p><code>ab</code>cd</p>', [select([0, 0], [0, 4]), mark('bold')]),
    edit('mark/boldTwiceOverCodeAndText', '<p><code>ab</code>cd</p>', [select([0, 0], [0, 4]), mark('bold'), mark('bold')]),
    edit('mark/highlightOverCodeOnly', '<p><code>ab</code>cd</p>', [select([0, 0], [0, 2]), mark('highlight')]),
    edit('mark/codeOverCodeAndText', '<p><code>ab</code>cd</p>', [select([0, 0], [0, 4]), mark('code')]),
    edit('mark/codeAtACaretInBold', '<p><strong>ab</strong></p>', [at(0, 2), mark('code'), type('x')]),
    edit('mark/codeOnAndOffAtACaretInBold', '<p><strong>ab</strong></p>', [at(0, 2), mark('code'), mark('code'), type('x')]),
    edit('mark/boldAtACaretInCode', '<p><code>ab</code></p>', [at(0, 2), mark('bold'), type('x')]),
    edit('mark/codeOffAtTheEndOfCode', '<p><code>ab</code></p>', [at(0, 2), mark('code'), type('x')]),
    edit('mark/codeOffThenItalicAtTheEndOfCode', '<p><code>ab</code></p>', [at(0, 2), mark('code'), mark('italic'), type('x')]),
    // Combinations, written in the schema's order whatever order they were chosen in.
    edit('mark/allSixOnASelection', '<p>abc</p>', [select([0, 0], [0, 3]), mark('highlight'), mark('underline'), mark('strike'), mark('italic'), mark('bold')]),
    edit('mark/allButCodeAtACaret', '<p>ab</p>', [at(0, 1), mark('underline'), mark('bold'), mark('highlight'), mark('strike'), mark('italic'), type('x')]),
    edit('mark/highlightOverBoldAndItalicRuns', '<p><strong>ab</strong><em>cd</em></p>', [select([0, 1], [0, 3]), mark('highlight')]),
    edit('mark/italicAtACaretInHighlight', '<p><mark>ab</mark></p>', [at(0, 1), mark('italic'), type('x')]),
    edit('mark/typeInsideEveryMark', '<p><strong><em><s><u><mark>ab</mark></u></s></em></strong></p>', [at(0, 1), type('x')]),
    edit('mark/underlineOffInsideNestedMarks', '<p><strong><em><s><u><mark>abc</mark></u></s></em></strong></p>', [select([0, 1], [0, 2]), mark('underline')]),
    edit('mark/strikeInATaskItem', taskList('ab', doneItem('cd')) + '<p></p>', [select([0, 0], [1, 2]), mark('strike')]),
    edit('mark/codeInANestedItem', `<ul><li><p>a</p>${ul('bc')}</li></ul><p></p>`, [select([1, 0], [1, 2]), mark('code')]),
    // Composed and decomposed text keeps its bytes under a mark.
    edit('mark/typeDecomposedInsideCode', '<p><code>ab</code></p>', [at(0, 1), type('e\u0301')]),
    edit('mark/underlineADecomposedLetter', '<p>cafe\u0301 caf\u00e9</p>', [select([0, 3], [0, 5]), mark('underline'), select([0, 9], [0, 10]), mark('highlight')]),
    // The web's keyboard shortcuts (Mod is Control in the headless editor).
    edit('mark/shortcutsAtACaret', '<p>ab</p>', [at(0, 1), key('Mod-u'), type('u'), key('Mod-u'), key('Mod-Shift-s'), type('s'), key('Mod-Shift-s'), key('Mod-e'), type('c'), key('Mod-e'), key('Mod-Shift-h'), type('h')]),
    edit('mark/shortcutsOnASelection', '<p>abc</p>', [select([0, 0], [0, 3]), key('Mod-b'), key('Mod-i'), key('Mod-u'), key('Mod-Shift-s'), key('Mod-Shift-h')]),
    edit('mark/codeShortcutOnASelection', '<p><strong>abc</strong></p>', [select([0, 1], [0, 2]), key('Mod-e')]),
    // Code is exitable: ArrowRight at the very end of a paragraph that ends in code types
    // a plain space. Anywhere else the headless editor has no browser to move the caret,
    // so only the end of the note is recorded.
    edit('mark/arrowRightLeavesCodeAtTheEnd', '<p>a<code>bc</code></p>', [at(0, 3), key('ArrowRight'), type('x')]),
    edit('mark/arrowRightLeavesCodeInAHeading', '<p>z</p><h1><code>bc</code></h1><p></p>', [at(1, 2), key('ArrowRight'), type('x')]),
    edit('mark/arrowRightAtTheEndOfUnderline', '<p>a<u>bc</u></p>', [at(0, 3), key('ArrowRight'), type('x')]),
  );
  return cases;
}

// ---------------------------------------------------------------------------
// Links (171-2)
// ---------------------------------------------------------------------------

/** A link as the web stores it: Tiptap's target and rel, the rel the sanitizer writes. */
const a = (href, text) => `<a target="_blank" rel="noopener noreferrer" href="${href}">${text}</a>`;

/** Stored links: which targets and forms the iOS gate opens editable, and which it refuses. */
function links() {
  const li = (text) => `<li><p>${text}</p></li>`;
  return [
    // Every scheme the web keeps, through the editor.
    ...[
      ['https', 'https://example.com/'], ['http', 'http://example.com'], ['mailto', 'mailto:someone@example.com'],
      ['tel', 'tel:+15551234'], ['ftp', 'ftp://example.com/f'], ['sms', 'sms:123'], ['xmpp', 'xmpp:a@example.com'],
      ['relativePath', '/notes/1'], ['fragment', '#top'], ['bareDomain', 'example.com'], ['query', '?q=1'],
      ['uppercaseScheme', 'HTTPS://EXAMPLE.COM/'], ['digitInScheme', 'a1:b'],
    ].map(([name, href]) => editor(`link/scheme-${name}`, `<p><a href="${href}">x</a></p>`, 'editable')),
    // Targets the editor drops on load: the link goes, the text stays.
    ...[
      ['javascript', 'javascript:alert(1)'], ['javascriptMixedCase', 'JaVaScRiPt:alert(1)'], ['data', 'data:text/html,x'],
      ['vbscript', 'vbscript:x'], ['matrix', 'matrix:r/x'], ['unknownScheme', 'foo:bar'], ['javascriptWithTab', 'java&#9;script:alert(1)'],
      ['empty', ''],
    ].map(([name, href]) => editor(`link/droppedByEditor-${name}`, `<p>a<a href="${href}">x</a>b</p>`, 'editable')),
    editor('link/noHrefDroppedByEditor', '<p><a>x</a></p>', 'editable'),
    // What the editor and sanitizer make of the attributes around a link.
    editor('link/titleAndClassDropped', '<p><a href="https://example.com" title="t" class="c" id="i">x</a></p>', 'editable'),
    editor('link/relRewritten', '<p><a href="https://example.com" target="_blank" rel="nofollow">x</a></p>', 'editable'),
    editor('link/targetSelfKept', '<p><a href="https://example.com" target="_self">x</a></p>', 'attribute'),
    editor('link/hrefEntities', '<p><a href="https://example.com/?a=1&amp;b=&quot;2&quot;&amp;c=&#39;3&#39;">x</a></p>', 'editable'),
    editor('link/hrefNbspAndUnicode', '<p><a href="https://example.com/caf\u00e9/&nbsp;x">x</a></p>', 'editable'),
    editor('link/hrefSpacesTrimmed', '<p><a href="  https://example.com/a b  ">x</a></p>', 'editable'),
    editor('link/hrefAngleBrackets', '<p><a href="https://example.com/&lt;x&gt;">x</a></p>', 'link'),
    editor('link/emoji', '<p><a href="https://example.com/">\u{1F469}\u200D\u{1F4BB} caf\u00e9</a></p>', 'editable'),
    // Links among the other marks and blocks.
    editor('link/withBoldInside', '<p><a href="https://example.com"><strong>b</strong>c</a></p>', 'editable'),
    editor('link/boldAroundTwoLinks', '<p><strong><a href="https://a.com">a</a> <a href="https://b.com">b</a></strong></p>', 'editable'),
    editor('link/acrossAHardBreak', '<p><a href="https://example.com">a<br>b</a></p>', 'editable'),
    editor('link/twoNeighboursTwoTargets', '<p><a href="https://a.com">a</a><a href="https://b.com">b</a></p>', 'editable'),
    editor('link/twoNeighboursOneTarget', '<p><a href="https://a.com">a</a><a href="https://a.com">b</a></p>', 'editable'),
    editor('link/inAHeading', '<h2>see <a href="https://example.com">x</a></h2><p></p>', 'editable'),
    editor('link/inAListItem', `<ul>${li('<a href="https://example.com">x</a>')}</ul><p></p>`, 'editable'),
    editor('link/inATickedTaskItem', `${taskList(doneItem('<a href="https://example.com">x</a>'))}<p></p>`, 'editable'),
    editor('link/codeInsideDropsTheLink', '<p><a href="https://example.com">a<code>b</code>c</a></p>', 'editable'),
    // A link in a note with a block from a later PR: still read-only, for that block.
    editor('link/withBlockquote', '<p><a href="https://example.com">x</a></p><blockquote><p>q</p></blockquote>', 'editable'),
    editor('link/withCodeBlock', '<p><a href="https://example.com">x</a></p><pre><code>y</code></pre><p></p>', 'editable'),
    editor('link/withRule', '<p><a href="https://example.com">x</a></p><hr><p></p>', 'editable'),
    editor('link/aligned', '<p style="text-align: center;"><a href="https://example.com">x</a></p>', 'editable'),
    editor('link/inATwoParagraphItem', `<ul><li><p><a href="https://example.com">x</a></p><p>y</p></li></ul><p></p>`, 'editable'),
    editor('link/inBlockquote', '<blockquote><p><a href="https://example.com">x</a></p></blockquote><p></p>', 'editable'),
    // Forms only an import or a hand-written note holds.
    imported('link/javascriptHrefRemoved', '<p><a target="_blank" rel="noopener noreferrer" href="javascript:alert(1)">x</a></p>', 'link'),
    imported('link/dataHrefRemoved', '<p><a href="data:text/html,x">x</a></p>', 'link'),
    imported('link/matrixKeptBySanitizerOnly', '<p><a target="_blank" rel="noopener noreferrer" href="matrix:r/x">x</a></p>', 'link'),
    imported('link/unknownSchemeKeptByNeither', '<p><a target="_blank" rel="noopener noreferrer" href="foo:bar">x</a></p>', 'link'),
    imported('link/emptyHref', '<p><a target="_blank" rel="noopener noreferrer" href="">x</a></p>', 'link'),
    imported('link/missingHref', '<p><a target="_blank" rel="noopener noreferrer">x</a></p>', 'link'),
    imported('link/noTarget', '<p><a href="https://example.com">x</a></p>', 'attribute'),
    imported('link/attributesInAnotherOrder', '<p><a href="https://example.com" target="_blank">x</a></p>', 'notStoredForm'),
    imported('link/classStripped', '<p><a target="_blank" rel="noopener noreferrer" href="https://example.com" class="c">x</a></p>', 'editable'),
    imported('link/dataAttributeKept', '<p><a target="_blank" rel="noopener noreferrer" href="https://example.com" data-x="1">x</a></p>', 'notStoredForm'),
    imported('link/linkInsideCode', `<p><code>${a('https://example.com', 'x')}</code></p>`, 'notStoredForm'),
    imported('link/codeInsideLink', `<p>${a('https://example.com', '<code>x</code>')}</p>`, 'notStoredForm'),
    imported('link/boldOutsideLink', `<p><strong>${a('https://example.com', 'x')}</strong></p>`, 'notStoredForm'),
    imported('link/splitSameTarget', `<p>${a('https://example.com', 'a')}${a('https://example.com', 'b')}</p>`, 'notStoredForm'),
    imported('link/angleBracketsInHref', '<p><a target="_blank" rel="noopener noreferrer" href="https://example.com/<x>">x</a></p>', 'link'),
    verbatim('link/hrefWithLeadingSpace', '<p><a target="_blank" rel="noopener noreferrer" href=" https://example.com">x</a></p>', 'link'),
    verbatim('link/relWithoutNoreferrer', '<p><a target="_blank" rel="noopener" href="https://example.com">x</a></p>', 'attribute'),
    verbatim('link/singleQuotedAttributes', "<p><a target='_blank' rel='noopener noreferrer' href='https://example.com'>x</a></p>", 'notStoredForm'),
    verbatim('link/javascriptHrefVerbatim', '<p><a target="_blank" rel="noopener noreferrer" href="javascript:alert(1)">x</a></p>', 'link'),
    verbatim('link/javascriptWithNewline', '<p><a target="_blank" rel="noopener noreferrer" href="java\nscript:alert(1)">x</a></p>', 'link'),
  ];
}

/**
 * Typing, keys, marks, the Link popover, autolink and paste around links (171-2).
 * No case ends a block in a typed space: the web stores it bare and drops it on its
 * next load, where iOS saves it as `&nbsp;` so it survives. Cases put text after it.
 */
function linkEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const type = (text) => ({ type: text });
  const keys = (text) => ({ typeKeys: text });
  const mark = (name) => ({ mark: name });
  const link = (address) => ({ link: address });
  const unlink = { unlink: true };
  const html = (value) => ({ pasteHTML: value });
  const text = (value) => ({ pasteText: value });
  const ul = (...items) => `<ul>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ul>`;
  const split = 'The web keeps the new link and the one loaded from the note as two marks, because their rel differs until the sanitizer runs, so it stores two neighbouring <a> with the same target. iOS stores one. The two-<a> form opens read-only on iOS until the web saves the note again.';
  const outsideSubset = (stored, why, caret) => ({ stored, ...(caret ? { caret } : {}), why, reason: 'outsideSubset' });
  const L = `<p>a${a('https://example.com', 'bc')}d</p>`;
  const E = `<p>a${a('https://example.com', 'bc')}</p>`;
  return [
    // Typing at and in a link. The link is inclusive (Tiptap ties it to autolink), so
    // text typed at its end joins it; a space typed there does not (autolink unlinks
    // trailing whitespace).
    edit('linkEdit/typeAtItsEnd', L, [at(0, 3), type('x')]),
    edit('linkEdit/typeKeysAtItsEnd', L, [at(0, 3), keys('x')]),
    edit('linkEdit/typeASpaceAtItsEnd', L, [at(0, 3), keys(' ')]),
    edit('linkEdit/typeAWordThenASpaceAtItsEnd', L, [at(0, 3), keys('x y')]),
    edit('linkEdit/typeTextEndingInASpaceAtItsEnd', L, [at(0, 3), type('x ')]),
    edit('linkEdit/typeASpaceInsideIt', L, [at(0, 2), keys(' ')]),
    edit('linkEdit/typeAtItsStart', L, [at(0, 1), type('x')]),
    edit('linkEdit/typeInsideIt', L, [at(0, 2), type('x')]),
    edit('linkEdit/typeAtTheStartOfTheParagraph', `<p>${a('https://example.com', 'ab')}c</p>`, [at(0, 0), type('x')]),
    edit('linkEdit/typeAtTheEndOfTheParagraph', E, [at(0, 3), type('x')]),
    edit('linkEdit/typeAQuoteAtItsEnd', E, [at(0, 3), keys('"')]),
    edit('linkEdit/typeAnEmDashAtItsEnd', E, [at(0, 3), keys('--')]),
    edit('linkEdit/typeAtTheEndOfBoldInIt', `<p>${a('https://a.com', '<strong>ab</strong>')}c</p>`, [at(0, 2), type('x')]),
    edit('linkEdit/typeBetweenTwoLinks', `<p>${a('https://a.com', 'ab')}${a('https://b.com', 'cd')}</p>`, [at(0, 2), type('x')]),
    edit('linkEdit/typeOverItsEnd', L, [select([0, 2], [0, 3]), type('x')]),
    edit('linkEdit/typeOverAllOfIt', L, [select([0, 1], [0, 3]), type('x')]),
    edit('linkEdit/typeOverItFromBefore', L, [select([0, 0], [0, 2]), type('x')]),
    edit('linkEdit/typeOverItsEndAndBeyond', L, [select([0, 2], [0, 4]), type('x')]),
    edit('linkEdit/typeKeysOverAllOfIt', L, [select([0, 1], [0, 3]), keys('xy')]),
    edit('linkEdit/backspaceAllThenType', L, [select([0, 1], [0, 3]), key('Backspace'), type('x')]),
    edit('linkEdit/backspaceItsLastLetterThenType', L, [at(0, 3), key('Backspace'), type('x')]),
    edit('linkEdit/pasteTextAtItsEnd', L, [at(0, 3), text('xy')]),
    edit('linkEdit/pasteTextEndingInASpaceAtItsEnd', L, [at(0, 3), text('x ')]),
    // Enter and the hard break never carry the link.
    edit('linkEdit/enterInsideThenType', L, [at(0, 2), key('Enter'), type('x')]),
    edit('linkEdit/enterAtItsEndThenType', L, [at(0, 3), key('Enter'), type('x')]),
    edit('linkEdit/hardBreakAtItsEndThenType', E, [at(0, 3), key('Shift-Enter'), type('x')]),
    // Enter and a hard break keep the marks at the caret for what is typed next, but not
    // the link; the break itself takes no mark. At the start of a paragraph nothing is kept.
    edit('linkEdit/hardBreakInsideThenType', E, [at(0, 2), key('Shift-Enter'), type('x')]),
    edit('linkEdit/hardBreakInBoldThenType', '<p><strong>ab</strong></p>', [at(0, 1), key('Shift-Enter'), type('x')]),
    edit('linkEdit/hardBreakAtTheEndOfBoldThenType', '<p><strong>ab</strong>c</p>', [at(0, 2), key('Shift-Enter'), type('x')]),
    edit('linkEdit/enterBeforeBoldThenType', '<p>a<strong>b</strong></p>', [at(0, 1), key('Enter'), type('x')]),
    edit('linkEdit/enterBeforeALinkThenType', L, [at(0, 1), key('Enter'), type('x')]),
    edit('linkEdit/enterAtTheStartOfALinkThenType', `<p>${a('https://example.com', 'ab')}</p>`, [at(0, 0), key('Enter'), type('x')]),
    edit('linkEdit/enterInsideALinkInAListItem', `<ul><li><p>${a('https://example.com', 'ab')}</p></li></ul><p></p>`, [at(0, 1), key('Enter'), type('x')]),
    // The link is exitable: ArrowRight at the end of the paragraph types a plain space.
    edit('linkEdit/arrowRightAtTheEnd', E, [at(0, 3), key('ArrowRight'), type('x')]),
    edit('linkEdit/arrowRightInAHeading', `<p>z</p><h1>${a('https://example.com', 'bc')}</h1><p></p>`, [at(1, 2), key('ArrowRight'), type('x')]),
    // Marks and links. Code excludes the link.
    edit('linkEdit/codeOverALink', L, [select([0, 0], [0, 4]), mark('code')]),
    edit('linkEdit/codeAtACaretInALink', L, [at(0, 2), mark('code'), type('x')]),
    edit('linkEdit/boldOverALink', L, [select([0, 0], [0, 4]), mark('bold')]),
    edit('linkEdit/boldAtACaretInALink', L, [at(0, 2), mark('bold'), type('x')]),
    edit('linkEdit/highlightPartOfALink', L, [select([0, 2], [0, 3]), mark('highlight')]),
    // The Link button and its popover: Save link and Remove link.
    edit('linkEdit/linkASelection', '<p>abcd</p>', [select([0, 1], [0, 3]), link('https://example.com')]),
    edit('linkEdit/linkASelectionNormalized', '<p>abcd</p>', [select([0, 1], [0, 3]), link('  HTTPS://Example.COM:443/a b?c d#e f  ')]),
    edit('linkEdit/linkMailto', '<p>abcd</p>', [select([0, 0], [0, 4]), link('mailto:someone@example.com')]),
    edit('linkEdit/linkTel', '<p>abcd</p>', [select([0, 0], [0, 4]), link('tel:+1 555 1234')]),
    edit('linkEdit/linkAtACaretInsertsTheAddress', '<p>ab</p>', [at(0, 1), link('https://Example.com')]),
    edit('linkEdit/linkAtACaretThenType', '<p>ab</p>', [at(0, 1), link('https://example.com'), type('x')]),
    edit('linkEdit/linkAtACaretThenTypeKeys', '<p>ab</p>', [at(0, 1), link('https://example.com'), keys('x y')]),
    edit('linkEdit/linkAtTheStartOfAnEmptyNote', '<p></p>', [at(0, 0), link('https://example.com')]),
    edit('linkEdit/changeWithTheCaretInside', L, [at(0, 2), link('https://other.org/')]),
    edit('linkEdit/changeWithTheCaretAtItsEnd', L, [at(0, 3), link('https://other.org/')]),
    edit('linkEdit/changeWithTheCaretAtItsStart', L, [at(0, 1), link('https://other.org/')]),
    edit('linkEdit/changeWithPartOfItSelected', L, [select([0, 1], [0, 2]), link('https://other.org/')]),
    edit('linkEdit/removeWithTheCaretInside', L, [at(0, 2), unlink]),
    edit('linkEdit/removeWithTheCaretAtItsEnd', L, [at(0, 3), unlink]),
    edit('linkEdit/removeWithTheCaretAtItsStart', L, [at(0, 1), unlink]),
    edit('linkEdit/removeWithPartOfItSelected', L, [select([0, 2], [0, 3]), unlink]),
    edit('linkEdit/removeInAHeading', `<h2>${a('https://example.com', 'ab')}</h2><p></p>`, [at(0, 1), unlink]),
    edit('linkEdit/removeOneOfTwoNeighbours', `<p>${a('https://a.com', 'ab')}${a('https://b.com', 'cd')}</p>`, [at(0, 3), unlink]),
    edit('linkEdit/changeOneOfTwoNeighbours', `<p>${a('https://a.com', 'ab')}${a('https://b.com', 'cd')}</p>`, [at(0, 2), link('https://c.com/')]),
    edit('linkEdit/linkOverPartOfALink', L, [select([0, 0], [0, 2]), link('https://other.org/')],
      outsideSubset(`<p>${a('https://other.org/', 'ab')}${a('https://example.com', 'c')}d</p>`, split)),
    edit('linkEdit/linkFromInsideALinkOut', L, [select([0, 2], [0, 4]), link('https://other.org/')],
      outsideSubset(`<p>a${a('https://example.com', 'b')}${a('https://other.org/', 'cd')}</p>`, split)),
    edit('linkEdit/linkAcrossParagraphs', '<p>ab</p><p>cd</p>', [select([0, 1], [1, 1]), link('https://example.com')]),
    edit('linkEdit/linkAcrossListItems', `${ul('ab', 'cd')}<p></p>`, [select([0, 1], [1, 1]), link('https://example.com')]),
    edit('linkEdit/linkOverCode', '<p><code>ab</code>cd</p>', [select([0, 0], [0, 4]), link('https://example.com')]),
    edit('linkEdit/linkOverBold', '<p><strong>ab</strong>cd</p>', [select([0, 1], [0, 3]), link('https://example.com')]),
    edit('linkEdit/linkOverAHardBreak', '<p>a<br>b</p>', [select([0, 0], [0, 3]), link('https://example.com')]),
    edit('linkEdit/linkInAHeading', '<h2>ab</h2><p></p>', [select([0, 0], [0, 2]), link('mailto:a@b.com')]),
    edit('linkEdit/linkInATickedTaskItem', `${taskList(doneItem('ab'))}<p></p>`, [select([0, 0], [0, 2]), link('https://example.com')]),
    edit('linkEdit/linkInANestedItem', `<ul><li><p>a</p>${ul('bc')}</li></ul><p></p>`, [select([1, 0], [1, 2]), link('https://example.com')]),
    edit('linkEdit/linkThenRemoveIt', '<p>abcd</p>', [select([0, 1], [0, 3]), link('https://example.com'), unlink]),
    // Autolink: a word linkify accepts becomes a link when a space, Enter or a hard
    // break follows it.
    edit('autolink/aDomainThenASpace', '<p></p>', [at(0, 0), keys('see example.com now')]),
    edit('autolink/typedInOneGo', '<p>z</p>', [at(0, 0), type('see example.com ')]),
    edit('autolink/aFullAddress', '<p></p>', [at(0, 0), keys('https://example.com/a?b=1#c x')]),
    edit('autolink/noSpaceNoLink', '<p></p>', [at(0, 0), keys('example.com')]),
    edit('autolink/anEmail', '<p>z</p>', [at(0, 0), keys('a@b.com ')]),
    edit('autolink/notATopLevelDomain', '<p>z</p>', [at(0, 0), keys('foo.notatld ')]),
    edit('autolink/aTrailingDot', '<p>z</p>', [at(0, 0), keys('example.org. ')]),
    edit('autolink/inParentheses', '<p>z</p>', [at(0, 0), keys('(example.org) ')]),
    edit('autolink/inSmartQuotes', '<p>z</p>', [at(0, 0), keys('"example.org" ')]),
    edit('autolink/beforeTheClosingQuote', '<p></p>', [at(0, 0), keys('"example.org"')]),
    edit('autolink/afterAnEmDash', '<p>z</p>', [at(0, 0), keys('x--example.org ')]),
    edit('autolink/anIPAddress', '<p>z</p>', [at(0, 0), keys('1.2.3.4 ')]),
    edit('autolink/localhost', '<p>z</p>', [at(0, 0), keys('localhost:3000 http://localhost:3000 ')]),
    edit('autolink/javascript', '<p>z</p>', [at(0, 0), keys('javascript:alert(1) ')]),
    edit('autolink/ftpAndWww', '<p>z</p>', [at(0, 0), keys('ftp://example.com www.example.com ')]),
    edit('autolink/anInternationalDomain', '<p>z</p>', [at(0, 0), keys('b\u00fccher.de ')]),
    edit('autolink/thenEnter', '<p></p>', [at(0, 0), keys('example.com'), key('Enter')]),
    edit('autolink/enterInTheMiddle', '<p>see example.org(now)</p>', [at(0, 15), key('Enter')]),
    edit('autolink/enterAfterTheWord', '<p>example.org(now)</p>', [at(0, 11), key('Enter')]),
    edit('autolink/enterInsideTheWord', '<p>example.org</p>', [at(0, 7), key('Enter')]),
    edit('autolink/thenAHardBreak', '<p></p>', [at(0, 0), keys('example.org'), key('Shift-Enter')]),
    edit('autolink/inAListItem', `${ul('z')}<p></p>`, [at(0, 0), keys('example.org ')]),
    edit('autolink/inAHeading', '<h1>z</h1><p></p>', [at(0, 0), keys('example.org ')]),
    edit('autolink/afterBold', '<p><strong>see</strong>z</p>', [at(0, 3), keys(' example.org ')]),
    edit('autolink/inCode', '<p><code>ab</code>z</p>', [at(0, 2), keys(' example.org ')]),
    edit('autolink/afterALink', L, [at(0, 3), keys(' example.org ')]),
    edit('autolink/aSpaceAfterExistingText', '<p>example.org(z)</p>', [at(0, 11), keys(' ')]),
    edit('autolink/aSpaceBeforeTheWord', '<p>xexample.org</p>', [at(0, 1), keys(' ')]),
    edit('autolink/aSpaceInsideALink', `<p>${a('http://example.org', 'example.org')}</p>`, [at(0, 7), keys(' ')]),
    edit('autolink/pastedSpace', '<p>example.org(z)</p>', [at(0, 11), text(' ')]),
    edit('autolink/backspaceThenSpace', `<p>${a('http://example.org', 'example.org')} xz</p>`, [at(0, 13), key('Backspace'), key('Backspace'), keys(' ')]),
    edit('autolink/aLetterAfterTheWord', '<p>example.org(z)</p>', [at(0, 11), keys('x ')]),
    edit('autolink/linkThenBackspaceUnderIt', '<p>z</p>', [at(0, 0), keys('example.org '), key('Backspace'), keys('x ')]),
    // Paste: links in pasted HTML, and addresses in pasted text.
    edit('linkPaste/aBareDomain', '<p>ab</p>', [at(0, 1), text('example.com')]),
    edit('linkPaste/anAddressInsideText', '<p>ab</p>', [at(0, 1), text('go to https://example.com now')]),
    edit('linkPaste/anEmailInsideText', '<p>ab</p>', [at(0, 1), text('mail a@b.com now')]),
    edit('linkPaste/anAddressOverASelectionWithASpace', '<p>abcd</p>', [select([0, 1], [0, 3]), text(' https://example.com/')]),
    edit('linkPaste/anAddressOverPartOfALink', L, [select([0, 1], [0, 2]), text('https://example.org/')]),
    edit('linkPaste/anAddressIntoCode', '<p><code>abcd</code></p>', [at(0, 2), text('https://example.com/')]),
    // The web's link-on-paste only sets the mark, so the label stays selected and typing
    // replaces it (171-2 review).
    edit('linkPaste/anAddressOverASelectionThenType', '<p>abcd</p>', [select([0, 1], [0, 3]), text('https://example.com/'), type('X')]),
    edit('linkPaste/htmlLinkOverASelectionThenType', '<p>abcd</p>', [select([0, 1], [0, 3]), html('<a href="https://example.com/">x</a>'), type('X')]),
    edit('linkPaste/anAddressOverASelectionInCode', '<p><code>abcd</code></p>', [select([0, 1], [0, 3]), text('https://example.com/')]),
    edit('linkPaste/linesWithAnAddressLast', '<p>ab</p>', [at(0, 1), text('one\nsee example.org')]),
    edit('linkPaste/anAddressAfterAWord', '<p>example.org</p>', [at(0, 11), text(' and more')]),
    edit('linkPaste/markdownLink', '<p>ab</p>', [at(0, 1), text('[site](https://example.com/)')]),
    edit('linkPaste/markdownLinkWithATitle', '<p>ab</p>', [at(0, 1), text('[site](https://example.com/ "t")')]),
    edit('linkPaste/markdownJavascriptLink', '<p>ab</p>', [at(0, 1), text('[x](javascript:alert(1))')]),
    edit('linkPaste/markdownLinkInHtml', '<p>ab</p>', [at(0, 1), html('<p>[x](https://a.com)</p>')]),
    edit('linkPaste/htmlFtpLink', '<p>ab</p>', [at(0, 1), html('<a href="ftp://example.com/">site</a>')]),
    edit('linkPaste/htmlRelativeLink', '<p>ab</p>', [at(0, 1), html('<a href="/x">site</a>')]),
    edit('linkPaste/htmlDataLink', '<p>ab</p>', [at(0, 1), html('<a href="data:text/html,x">site</a>')]),
    edit('linkPaste/htmlNoHref', '<p>ab</p>', [at(0, 1), html('<a>site</a>')]),
    edit('linkPaste/htmlEmptyHref', '<p>ab</p>', [at(0, 1), html('<a href="">site</a>')]),
    edit('linkPaste/htmlJavascriptWithATab', '<p>ab</p>', [at(0, 1), html('<a href="java&#9;script:alert(1)">x</a>')]),
    edit('linkPaste/htmlUppercase', '<p>ab</p>', [at(0, 1), html('<a href="HTTPS://A.COM/">x</a>')]),
    edit('linkPaste/htmlTel', '<p>ab</p>', [at(0, 1), html('<a href="tel:+1 555">x</a>')]),
    edit('linkPaste/htmlHrefWithSpaces', '<p>ab</p>', [at(0, 1), html('<a href=" https://a.com/x y ">x</a>')]),
    edit('linkPaste/htmlHrefEntities', '<p>ab</p>', [at(0, 1), html('<a href="https://a.com/?a=1&amp;b=&quot;2&quot;">x</a>')]),
    edit('linkPaste/htmlHrefNbsp', '<p>ab</p>', [at(0, 1), html('<a href="https://a.com/&nbsp;x">x</a>')]),
    edit('linkPaste/htmlHrefAngleBrackets', '<p>ab</p>', [at(0, 1), html('<a href="https://a.com/?a=&lt;b&gt;">x</a>')],
      outsideSubset('<p>axb</p>', 'The web keeps a target with < or > in it. Browsers disagree on how to write those in an attribute, so iOS keeps such a link out of the editor and pastes its text alone.')),
    edit('linkPaste/htmlTargetSelf', '<p>ab</p>', [at(0, 1), html('<a href="https://example.com/" target="_self" title="t" class="c">site</a>')],
      outsideSubset(`<p>a${a('https://example.com/', 'site')}b</p>`, 'The web keeps a pasted target other than _blank, and then the rel Tiptap gives it, which iOS cannot hold. iOS makes it the usual link.')),
    edit('linkPaste/htmlBoldInsideALink', '<p>ab</p>', [at(0, 1), html('<a href="https://a.com/"><b>x</b>y</a>')]),
    edit('linkPaste/htmlUnderlinedLink', '<p>ab</p>', [at(0, 1), html('<a href="https://a.com/"><u>x</u></a>')]),
    edit('linkPaste/htmlLinkIntoCode', '<p><code>ab</code></p>', [at(0, 1), html('<a href="https://a.com/">x</a>')]),
    edit('linkPaste/htmlLinkAndAnAddress', '<p>ab</p>', [at(0, 1), html('<p>see https://a.com/ and <a href="https://b.com/">b</a></p>')]),
    edit('linkPaste/htmlLinkIntoALink', L, [at(0, 2), html('<a href="https://a.com/">x</a>')]),
    edit('linkPaste/htmlTwoParagraphsWithLinks', '<p>ab</p>', [at(0, 1), html('<p><a href="https://a.com/">x</a></p><p>y <a href="https://b.com/">z</a></p>')]),
    edit('linkPaste/htmlLinkAroundAHeading', '<p>ab</p>', [at(0, 2), html('<a href="https://a.com/"><h2>T</h2></a><p>x</p>')]),
  ];
}

/**
 * What the Link popover stores for an address the writer typed, or null where it shows
 * "Enter a full web address, email link, or phone link." (`parseLinkAddress`). iOS checks
 * its own parser against every one (`LinkAddressTests.swift`).
 */
// Left out on purpose: inputs whose result changed with the URL standard, so Node 20
// (CI) and newer Node and browsers disagree. A space just before `?` or `#` in an opaque
// path (`tel:1 ?x`) and `^` in a path are percent-encoded only by the newer parsers.
function linkAddressInputs() {
  return [
    'https://example.com', 'https://example.com/', 'HTTPS://EXAMPLE.COM/Path', 'HtTp://Example.Com', 'http://example.com:80/',
    'https://example.com:443/x', 'https://example.com:8080', 'https://example.com:0080/', 'https://EXAMPLE.com:443',
    'http://example.com:443', 'https://example.com:/', 'https://example.com:99999', 'https://example.com:+80',
    'example.com', 'www.example.com', 'ftp://example.com', 'javascript:alert(1)', 'data:text/html,x', 'sms:123', '', '   ',
    'mailto:a@b.com', 'MAILTO:A@B.COM', 'mailto:', 'mailto:a b@c.com', 'mailto:\u00fc@b.com', 'mailto:a@b.com?subject=Hi there',
    'mailto:a@b.com?x="<>`\'', 'mailto:a#b"`', 'mailto:%', 'mailto:/x', 'mailto://x', 'mailto:a\\b',
    'tel:+15551234', 'tel:+1 555 1234', 'tel:+1 555 ', 'tel:', 'tel:+1(555)123', 'tel:1 2?a b#c d',
    'tel:1\u007f2', 'tel:1{2}^3|', 'tel:\u0000', '  tel:123  ', 'tel:  123',
    '  https://example.com  ', '\u00a0https://example.com\u2003', '\ufeffhttps://example.com', '\u0001https://example.com\u0002',
    'https://example.com/a b', 'https://example.com/?q=a b&c="d"\'e', 'https://example.com/#frag ment"<>`',
    'https://example.com/a?x=`{}^|', 'https://example.com/a#`{}^|\'', 'https://example.com/<x>',
    'https://example.com/\u00fc', 'https://example.com/\u00fc?\u00fc#\u00fc', 'https://example.com/\u{1F600}',
    'https://example.com/a?b=\u{1F600}#\u{1F600}', 'https://example.com/\'q\'', 'https://example.com/\tx\ny',
    'https://example.com/\u0000', 'https://example.com/\u007f', 'https://example.com/%7e%zz', 'https://example.com/%',
    'https://example.com/?a=%zz', 'https://example.com/a%2fb',
    'https://example.com/a/../b/./c', 'https://example.com/a/%2e%2E/b/.%2e/c/%2e', 'https://example.com/./', 'https://example.com/..',
    'https://example.com/a/..', 'https://example.com/a/.', 'https://example.com/%2E', 'https://example.com//a//',
    'https://example.com\\path\\x', 'https://ex\\ample.com', 'https:example.com', 'https:/example.com', 'https:///example.com',
    'https:\\\\example.com', 'https:\\/example.com', 'https://', 'https://example.com?', 'https://example.com#',
    'https://example.com/a#b#c', 'https://example.com/a?b?c', 'https://a.b.c.d.e/f?g#h',
    'https://user:pass@example.com/', 'https://us er:p@ss@example.com/', 'https://u:p:q@example.com', 'https://u%40@example.com',
    'https://@example.com', 'https://:@example.com', 'https://user@example.com', 'https://user@',
    'https://exa mple.com', 'https://exa%20mple.com/', 'https://exa%zzmple.com', 'https://ex%41mple.com/', 'https://ex%2Ample.com',
    'https://a%2e.com', 'https://exa_mple.com/', 'https://exa*mple.com/', 'https://-example-.com/', 'https://a..b/',
    'https://Example.COM./', 'https://xn--bcher-kva.de/', 'https://x/', 'https://exam:ple.com', 'https://[', 'http://[::1]/',
    'https://b\u00fccher.de', 'https://ex\u00a0ample.com', 'https://ex%c3%bcmple.com',
    'http://localhost:3000', 'http://127.0.0.1', 'http://0x7f.1/', 'http://2130706433/', 'http://017700000001/',
    'http://1.2.3.4.5/', 'http://1.2.3.256/', 'https://1.2.3/', 'https://0/', 'https://09/', 'https://0x/', 'https://1.0x2/',
    'https://example.123/', 'https://example.0x1/', 'https://foo.09/', 'https://1.2.3.4./', 'https://4294967295/',
    'https://4294967296/', 'https://0xffffffff/', 'https://256.1/',
  ];
}

const ONE_MARK = { underline: ['<u>', '</u>'], strike: ['<s>', '</s>'], code: ['<code>', '</code>'], highlight: ['<mark>', '</mark>'] };
const wrapOne = (name, text) => `${ONE_MARK[name][0]}${text}${ONE_MARK[name][1]}`;

/**
 * Quotes, code blocks and rules (171-3): the stored forms the web writes for each, which
 * iOS opens editable, and forms it would not write, which stay read-only.
 */
function blocks() {
  return [
    editor('code/linesAndBlankLines', '<pre><code>line one\n\nline three</code></pre><p></p>', 'editable'),
    editor('code/tabsSpacesAndEntities', '<pre><code>\tif (a &lt; b &amp;&amp; c &gt; d) {\n\n  x = "y";\u00a0\'z\'\n}</code></pre><p></p>', 'editable'),
    editor('code/trailingNewline', '<pre><code>a\n</code></pre><p></p>', 'editable'),
    editor('code/leadingNewline', '<pre><code>\na</code></pre><p></p>', 'editable'),
    editor('code/empty', '<pre><code></code></pre><p></p>', 'editable'),
    editor('code/carriageReturns', '<pre><code>a\r\nb\rc</code></pre><p></p>', 'editable'),
    editor('code/preWithoutCode', '<pre>plain pre</pre><p></p>', 'editable'),
    editor('code/marksInsideAreDropped', '<pre><code>a <strong>b</strong> <em>c</em></code></pre><p></p>', 'editable'),
    editor('code/breakInsideIsALine', '<pre><code>a<br>b</code></pre><p></p>', 'editable'),
    editor('code/last', '<pre><code>a</code></pre>', 'editable'),
    editor('code/longLine', `<pre><code>${'x'.repeat(240)}</code></pre><p></p>`, 'editable'),
    editor('code/lineSeparator', '<pre><code>a\u2028b</code></pre><p></p>', 'whitespace'),
    editor('code/twoBlocks', '<pre><code>a</code></pre><pre><code>b</code></pre><p></p>', 'editable'),
    imported('code/preWithoutCodeImported', '<pre>plain pre</pre>', 'notStoredForm'),
    verbatim('code/languageClass', '<pre><code class="language-js">a</code></pre><p></p>', 'notStoredForm'),
    verbatim('code/preAttribute', '<pre class="x"><code>a</code></pre><p></p>', 'notStoredForm'),
    editor('quote/paragraphs', '<blockquote><p>a</p><p>b</p></blockquote><p></p>', 'editable'),
    editor('quote/last', '<blockquote><p>Quoted</p></blockquote>', 'editable'),
    editor('quote/empty', '<blockquote></blockquote><p></p>', 'editable'),
    editor('quote/emptyParagraph', '<blockquote><p></p></blockquote><p></p>', 'editable'),
    editor('quote/heading', '<blockquote><h2>h</h2><p>x</p></blockquote><p></p>', 'editable'),
    editor('quote/holdsList', '<blockquote><ul><li><p>a</p></li></ul></blockquote><p></p>', 'editable'),
    editor('quote/holdsNestedList', '<blockquote><ol><li><p>a</p><ol><li><p>b</p></li></ol></li></ol><p>c</p></blockquote><p></p>', 'editable'),
    editor('quote/holdsChecklist', '<blockquote><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>a</p></li></ul></blockquote><p></p>', 'editable'),
    editor('quote/nested', '<blockquote><blockquote><p>a</p></blockquote><p>b</p></blockquote><p></p>', 'editable'),
    editor('quote/holdsCode', '<blockquote><pre><code>x\n\ty</code></pre></blockquote><p></p>', 'editable'),
    editor('quote/holdsRule', '<blockquote><p>a</p><hr><p>b</p></blockquote><p></p>', 'editable'),
    editor('quote/endsInRule', '<blockquote><p>a</p><hr></blockquote><p></p>', 'editable'),
    editor('quote/bareText', '<blockquote>bare</blockquote><p></p>', 'editable'),
    editor('quote/styleDroppedByEditor', '<blockquote style="text-align: center;"><p>q</p></blockquote><p></p>', 'editable'),
    editor('quote/marksAndLink', '<blockquote><p><strong>b</strong> <em>i</em> <a href="https://example.com">l</a></p></blockquote><p></p>', 'editable'),
    editor('quote/twoQuotes', '<blockquote><p>a</p></blockquote><blockquote><p>b</p></blockquote><p></p>', 'editable'),
    editor('quote/alignedParagraphInside', '<blockquote><p style="text-align: center;">c</p></blockquote><p></p>', 'editable'),
    editor('quote/twoParagraphItemInside', '<blockquote><ul><li><p>a</p><p>b</p></li></ul></blockquote><p></p>', 'editable'),
    imported('quote/emptyImported', '<blockquote></blockquote>', 'notStoredForm'),
    verbatim('quote/classAttribute', '<blockquote class="x"><p>q</p></blockquote><p></p>', 'notStoredForm'),
    editor('rule/betweenParagraphs', '<p>above</p><hr><p>below</p>', 'editable'),
    editor('rule/first', '<hr><p>a</p>', 'editable'),
    editor('rule/last', '<p>a</p><hr>', 'editable'),
    editor('rule/two', '<p>a</p><hr><hr><p>b</p>', 'editable'),
    editor('rule/selfClosing', '<p>a</p><hr/><p>b</p>', 'editable'),
    verbatim('rule/selfClosingVerbatim', '<p>a</p><hr/><p>b</p>', 'notStoredForm'),
    verbatim('rule/classAttribute', '<p>a</p><hr class="x"><p>b</p>', 'notStoredForm'),
    editor('blocks/everyBlock', '<h1>T</h1><blockquote><p>q <strong>b</strong></p><ul><li><p>i</p></li></ul></blockquote><pre><code>c\n\n\tt</code></pre><hr><p>end</p>', 'editable'),
  ];
}

/**
 * Editing quotes, code blocks and rules (171-3): what the web stores after each key,
 * command, input rule and paste.
 */
function blockEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const keys = (value) => ({ typeKeys: value });
  const command = (name) => ({ command: name });
  const mark = (name) => ({ mark: name });
  const html = (text) => ({ pasteHTML: text });
  const text = (value) => ({ pasteText: value });
  const outsideSubset = (stored, why, caret) => ({ stored, ...(caret ? { caret } : {}), why, reason: 'outsideSubset' });
  const q = (...children) => `<blockquote>${children.join('')}</blockquote>`;
  const p = (content = '') => `<p>${content}</p>`;
  const code = (content = '') => `<pre><code>${content}</code></pre>`;
  const ul = (...items) => `<ul>${items.map((item) => `<li><p>${item}</p></li>`).join('')}</ul>`;
  const z = p('z');
  return [
    // Quotes: Return
    edit('quoteEdit/returnSplits', `${q(p('abcd'))}${z}`, [at(0, 2), key('Enter')]),
    edit('quoteEdit/returnInEmptyLast', `${q(p('a'), p())}${z}`, [at(1, 0), key('Enter')]),
    edit('quoteEdit/returnInEmptyFirst', `${q(p(), p('a'))}${z}`, [at(0, 0), key('Enter')]),
    edit('quoteEdit/returnInEmptyMiddle', `${q(p('a'), p(), p('b'))}${z}`, [at(1, 0), key('Enter')]),
    edit('quoteEdit/returnInEmptyOnly', `${p('x')}${q(p())}${z}`, [at(1, 0), key('Enter')]),
    edit('quoteEdit/returnInEmptyNested', `${q(p('a'), q(p('b'), p()))}${z}`, [at(2, 0), key('Enter')]),
    edit('quoteEdit/returnInEmptyHeading', `${q(p('a'), '<h2></h2>')}${z}`, [at(1, 0), key('Enter')]),
    edit('quoteEdit/hardBreak', `${q(p('abcd'))}${z}`, [at(0, 2), key('Shift-Enter'), keys('x')]),
    // Quotes: Backspace
    edit('quoteEdit/backspaceSecondBlock', `${q(p('a'), p('bc'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceMiddleBlock', `${q(p('a'), p('bc'), p('d'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceFirstBlockAfterParagraph', `${p('x')}${q(p('ab'), p('c'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceFirstBlockOfNote', `${q(p('ab'))}${z}`, [at(0, 0), key('Backspace')]),
    edit('quoteEdit/backspaceJoinsTwoQuotes', `${q(p('a'))}${q(p('b'), p('c'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceFirstOfNestedQuote', `${p('x')}${q(q(p('b')), p('c'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceCodeInQuote', `${q(p('y'), code('ab'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceAfterQuoteJoinsText', `${q(p('a'))}${p('<strong>b</strong>c')}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceEmptyAfterQuote', `${q(p('a'))}${p()}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceHeadingAfterQuote', `${q(p('a'))}<h2>h</h2>${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceAfterQuoteEndingInList', `${q(ul('a'))}${p('b')}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceAfterQuoteEndingInRule', `${q(p('a'), '<hr>')}${p('b')}${z}`, [at(1, 0), key('Backspace')]),
    edit('quoteEdit/backspaceAfterNestedQuote', `${q(p('a'), q(p('b')))}${p('cd')}${z}`, [at(2, 0), key('Backspace')]),
    edit('quoteEdit/backspaceFirstItemInQuote', `${q(ul('b'))}${z}`, [at(0, 0), key('Backspace')]),
    edit('quoteEdit/backspaceItemAfterParagraphInQuote', `${q(p('a'), ul('b'))}${z}`, [at(1, 0), key('Backspace')]),
    // Quotes: Delete
    edit('quoteEdit/deleteBeforeQuote', `${p('x')}${q(p('b'), p('c'))}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteEmptyBeforeQuote', `${p()}${q(p('b'))}${z}`, [at(0, 0), key('Delete')]),
    edit('quoteEdit/deleteBeforeQuoteStartingWithList', `${p('x')}${q(ul('b'))}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteBeforeNestedQuote', `${p('x')}${q(q(p('b')), p('c'))}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteAtEndOfQuote', `${q(p('a'))}${p('bc')}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteAtEndOfQuoteBeforeList', `${q(p('a'))}${ul('b', 'c')}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteAtEndOfQuoteBeforeCode', `${q(p('a'))}${code('b\nc')}${z}`, [at(0, 1), key('Delete')]),
    edit('quoteEdit/deleteAtEndOfNestedQuote', `${q(p('a'), q(p('b')))}${p('cd')}${z}`, [at(1, 1), key('Delete')]),
    edit('quoteEdit/deleteJoinsTwoQuotes', `${q(p('a'))}${q(p('b'))}${z}`, [at(0, 1), key('Delete')]),
    // Quotes: the Quote button and its shortcut
    edit('quoteEdit/commandWraps', `${p('ab')}${z}`, [at(0, 1), command('blockquote')]),
    edit('quoteEdit/commandWrapsSelection', `${p('ab')}${p('cd')}${p('ef')}`, [select([0, 1], [1, 1]), command('blockquote')]),
    edit('quoteEdit/commandWrapsHeading', `<h2>ab</h2>${z}`, [at(0, 1), command('blockquote')]),
    edit('quoteEdit/commandWrapsParagraphAndList', `${p('x')}${ul('ab')}${p()}`, [select([0, 0], [1, 1]), command('blockquote')]),
    edit('quoteEdit/commandWrapsCode', `${code('ab\ncd')}${z}`, [at(0, 1), command('blockquote')]),
    edit('quoteEdit/commandInListItemDoesNothing', `${ul('a')}${p()}`, [at(0, 0), command('blockquote')]),
    edit('quoteEdit/commandLifts', `${q(p('ab'))}${z}`, [at(0, 1), command('blockquote')]),
    edit('quoteEdit/commandLiftsMiddle', `${q(p('a'), p('b'), p('c'))}${z}`, [at(1, 0), command('blockquote')]),
    edit('quoteEdit/commandLiftsNested', `${q(p('a'), q(p('b')))}${z}`, [at(1, 0), command('blockquote')]),
    edit('quoteEdit/commandInListInQuote', `${q(ul('a', 'b'))}${z}`, [at(1, 0), command('blockquote')]),
    edit('quoteEdit/commandNestsQuoteAndParagraph', `${q(p('a'))}${p('b')}${z}`, [select([0, 0], [1, 1]), command('blockquote')]),
    edit('quoteEdit/commandOverTwoQuotesDoesNothing', `${q(p('a'))}${q(p('b'))}${z}`, [select([0, 0], [1, 1]), command('blockquote')]),
    edit('quoteEdit/shortcut', `${p('ab')}${z}`, [at(0, 1), key('Mod-Shift-b')]),
    // Quotes: the input rule
    edit('quoteEdit/inputRule', `${p('x')}${p()}`, [at(1, 0), keys('> quoted')]),
    edit('quoteEdit/inputRuleKeepsText', `${p('x')}${p('tail')}`, [at(1, 0), keys('> ')]),
    edit('quoteEdit/inputRuleInHeading', `<h2>ab</h2>${z}`, [at(0, 0), keys('> ')]),
    edit('quoteEdit/inputRuleJoinsQuoteBefore', `${q(p('a'))}${p('bc')}${z}`, [at(1, 0), keys('> ')]),
    edit('quoteEdit/inputRuleNests', `${q(p())}${z}`, [at(0, 0), keys('> ')]),
    edit('quoteEdit/inputRuleMidLineDoesNothing', p('ab'), [at(0, 2), keys(' > c')]),
    edit('quoteEdit/inputRuleInListItemDoesNothing', `${ul('')}${z}`, [at(0, 0), keys('> x')]),
    edit('quoteEdit/inputRuleUndoneByBackspace', `${p('x')}${p()}`, [at(1, 0), keys('> '), key('Backspace'), keys('y')]),
    edit('quoteEdit/returnAfterGreaterThan', `${p('x')}${p('&gt;')}${z}`, [at(1, 1), key('Enter')]),
    // Quotes: what works inside one
    edit('quoteEdit/boldInQuote', `${q(p('ab'))}${z}`, [select([0, 0], [0, 2]), key('Mod-b')]),
    edit('quoteEdit/listInQuote', `${q(p('ab'))}${z}`, [at(0, 1), command('bulletList')]),
    edit('quoteEdit/tabInListInQuote', `${q(ul('a', 'b'))}${z}`, [at(1, 0), key('Tab')]),
    edit('quoteEdit/headingInQuote', `${q(p('ab'))}${z}`, [at(0, 1), command('heading2')]),
    edit('quoteEdit/selectionIntoQuote', `${p('ab')}${q(p('cd'))}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('quoteEdit/selectionOutOfQuote', `${q(p('ab'))}${p('cd')}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),

    // Code blocks: Return
    edit('codeEdit/returnAddsLine', `${code('abcd')}${z}`, [at(0, 2), key('Enter')]),
    edit('codeEdit/returnKeepsNoIndent', `${code('  ab')}${z}`, [at(0, 4), key('Enter'), keys('c')]),
    edit('codeEdit/tripleReturnLeaves', `${code('a')}${z}`, [at(0, 1), key('Enter'), key('Enter'), key('Enter'), keys('X')]),
    edit('codeEdit/returnAfterBlankLinesInside', `${code('a\n\nb')}${z}`, [at(0, 2), key('Enter')]),
    edit('codeEdit/shiftReturnLeaves', `${code('ab\ncd')}${z}`, [at(0, 1), key('Shift-Enter'), keys('x')]),
    edit('codeEdit/shiftReturnKeepsSelection', `${code('abc\nde')}${z}`, [select([0, 1], [0, 5]), key('Shift-Enter'), keys('X')]),
    edit('codeEdit/shiftReturnInQuote', `${q(code('ab'))}${z}`, [at(0, 2), key('Shift-Enter'), keys('x')]),
    // Code blocks: Backspace
    edit('codeEdit/backspaceEmptyBlock', `${p('x')}${code()}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceAtStartOfNote', `${code('ab')}${z}`, [at(0, 0), key('Backspace')]),
    edit('codeEdit/backspaceEmptyBlockInQuote', `${q(p('y'), code())}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceJoinsLines', `${code('ab\ncd')}${z}`, [at(0, 3), key('Backspace')]),
    edit('codeEdit/backspaceJoinsParagraph', `${p('x')}${code('ab\ncd')}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceJoinsHeading', `<h2>x</h2>${code('ab\ncd')}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceJoinsListItem', `${ul('x')}${code('ab\ncd')}${z}`, [at(1, 0), key('Backspace')],
      outsideSubset(`${ul('xab<br>cd')}${z}`, 'The web keeps the line break as a raw newline in the item, outside v1. iOS makes it a hard break.')),
    edit('codeEdit/backspaceJoinsCode', `${code('x\ny')}${code('ab\ncd')}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceAfterRule', `${p('a')}<hr>${code('ab\ncd')}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceParagraphIntoCode', `${code('ab')}${p('<strong>c</strong>d<br>e')}${z}`, [at(1, 0), key('Backspace')]),
    edit('codeEdit/backspaceEmptyParagraphAfterCode', `${code('ab')}${p()}${z}`, [at(1, 0), key('Backspace')]),
    // Code blocks: Delete
    edit('codeEdit/deleteParagraphBeforeCode', `${p('x')}${code('ab\ncd')}${z}`, [at(0, 1), key('Delete')]),
    edit('codeEdit/deleteCodeBeforeParagraph', `${code('ab\ncd')}${p('<em>e</em>f')}${z}`, [at(0, 5), key('Delete')]),
    edit('codeEdit/deleteCodeBeforeList', `${code('ab')}${ul('c')}${z}`, [at(0, 2), key('Delete')]),
    edit('codeEdit/deleteCodeBeforeQuote', `${code('ab')}${q(p('c'))}${z}`, [at(0, 2), key('Delete')]),
    edit('codeEdit/deleteEmptyCode', `${code()}${p('a')}${z}`, [at(0, 0), key('Delete')]),
    edit('codeEdit/deleteLastEmptyLine', `${code('a\n')}${p('b')}${z}`, [at(0, 2), key('Delete')]),
    edit('codeEdit/deleteJoinsLines', `${code('ab\ncd')}${z}`, [at(0, 2), key('Delete')]),
    // Code blocks: the Code block button
    edit('codeEdit/commandMakesCode', `${p('<strong>a</strong>b<br>c')}${z}`, [at(0, 1), command('codeBlock')]),
    edit('codeEdit/commandOnHeading', `<h2>ab</h2>${z}`, [at(0, 1), command('codeBlock')]),
    edit('codeEdit/commandOnTwoParagraphs', `${p('ab')}${p('cd')}${z}`, [select([0, 1], [1, 1]), command('codeBlock')]),
    edit('codeEdit/commandOnListItem', `${ul('a', 'b', 'c')}${p()}`, [at(1, 0), command('codeBlock')]),
    edit('codeEdit/commandOnItemInQuote', `${q(ul('a'))}${p()}`, [at(0, 0), command('codeBlock')]),
    edit('codeEdit/commandOnParagraphAndList', `${p('x')}${ul('a')}${p()}`, [select([0, 0], [1, 1]), command('codeBlock')]),
    edit('codeEdit/commandOff', `${code('ab\ncd')}${z}`, [at(0, 1), command('codeBlock')]),
    edit('codeEdit/commandOffInQuote', `${q(code('ab\ncd'))}${z}`, [at(0, 1), command('codeBlock')]),
    edit('codeEdit/commandOnCodeAndParagraph', `${code('a')}${p('b')}${z}`, [select([0, 0], [1, 1]), command('codeBlock')]),
    edit('codeEdit/headingOnCode', `${code('ab\ncd')}${p()}`, [at(0, 1), command('heading2')]),
    edit('codeEdit/paragraphOnCode', `${code('ab\ncd')}${z}`, [at(0, 1), command('paragraph')]),
    // Code blocks: the input rule
    edit('codeEdit/inputRule', `${p('x')}${p()}`, [at(1, 0), keys('``` ab')]),
    edit('codeEdit/inputRuleWithLanguage', `${p('x')}${p()}`, [at(1, 0), keys('```js ')]),
    edit('codeEdit/inputRuleTildes', `${p('x')}${p('tail')}`, [at(1, 0), keys('~~~ ')]),
    edit('codeEdit/inputRuleKeepsTextWithoutMarks', `${p('x')}${p('<strong>bo</strong>ld<br>two')}`, [at(1, 0), keys('``` ')]),
    edit('codeEdit/inputRuleInHeading', `<h2></h2>${z}`, [at(0, 0), keys('``` ')]),
    edit('codeEdit/inputRuleInQuote', `${q(p())}${z}`, [at(0, 0), keys('``` ')]),
    edit('codeEdit/inputRuleAfterCode', `${code('a')}${p()}${z}`, [at(1, 0), keys('``` ')]),
    edit('codeEdit/inputRuleMidLineDoesNothing', p('ab'), [at(0, 2), keys(' ``` c')]),
    edit('codeEdit/inputRuleInListItemDoesNothing', `${ul('')}${z}`, [at(0, 0), keys('``` x')]),
    edit('codeEdit/inputRuleUndoneByBackspace', `${p('x')}${p()}`, [at(1, 0), keys('``` '), key('Backspace'), keys('y')]),
    edit('codeEdit/returnAfterBackticks', `${p('x')}${p('```')}${z}`, [at(1, 3), key('Enter')]),
    // Code blocks: what does not happen inside one
    edit('codeEdit/noSmartTypography', `${code()}${z}`, [at(0, 0), keys('say "hi" -- don\'t...')]),
    edit('codeEdit/noBoldAtCaret', `${code('ab')}${z}`, [at(0, 1), key('Mod-b'), keys('x')]),
    edit('codeEdit/noBoldOnSelection', `${code('ab')}${z}`, [select([0, 0], [0, 2]), key('Mod-b')]),
    edit('codeEdit/boldAcrossCodeAndParagraph', `${code('ab')}${p('cd')}${z}`, [select([0, 0], [1, 2]), mark('bold')]),
    edit('codeEdit/noAutolink', `${code()}${z}`, [at(0, 0), keys('see example.com ')]),
    edit('codeEdit/noBlockInputRules', `${code()}${z}`, [at(0, 0), keys('> ``` --- x')]),
    edit('codeEdit/tabDoesNothing', `${code('ab')}${z}`, [at(0, 1), key('Tab')]),
    edit('codeEdit/pasteTextKeepsLines', `${code('ab')}${z}`, [at(0, 1), text('x\n\ty\nz')]),
    // Review of PR #389: CR LF and CR on the clipboard are lines; an address pasted over
    // a selection in code is text, not a link.
    edit('codeEdit/pasteTextCarriageReturns', `${code('ab')}${z}`, [at(0, 1), text('x\r\ny\rz')]),
    edit('codeEdit/pasteAddressOverSelection', `${code('abcd')}${z}`, [select([0, 1], [0, 3]), text('https://example.com')]),
    edit('codeEdit/selectionFromCodeIntoParagraph', `${code('ab')}${p('cd')}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('codeEdit/selectionFromParagraphIntoCode', `${p('ab')}${code('cd')}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),

    // Rules: the Rule button
    edit('ruleEdit/commandInMiddle', p('abcd'), [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandAtEnd', `${p('ab')}${p('cd')}`, [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandAtStart', `${p('ab')}${p('cd')}`, [at(1, 0), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandInEmptyParagraph', `${p('a')}${p()}${z}`, [at(1, 0), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandInEmptyHeading', `${p('a')}<h2></h2>${z}`, [at(1, 0), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandAtEndOfNote', p('ab'), [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandSplitsHeading', `<h2>abcd</h2>${z}`, [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandSplitsCode', `${code('ab\ncd')}${z}`, [at(0, 1), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandInQuote', `${q(p('abcd'))}${z}`, [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandAtEndOfQuote', `${q(p('ab'))}${z}`, [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandOverSelection', `${p('abcd')}${p('efgh')}${z}`, [select([0, 2], [1, 2]), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandKeepsBold', `${p('<strong>abcd</strong>')}${z}`, [at(0, 2), command('horizontalRule'), keys('X')]),
    edit('ruleEdit/commandInListItem', `${ul('ab')}${z}`, [at(0, 1), command('horizontalRule')]),
    // Rules: Backspace and Delete beside one
    edit('ruleEdit/backspaceAfterRule', `${p('a')}<hr>${p('bc')}`, [at(1, 0), key('Backspace')]),
    edit('ruleEdit/backspaceEmptyAfterRuleTwice', `${p('a')}<hr>${p()}${z}`, [at(1, 0), key('Backspace'), key('Backspace')]),
    edit('ruleEdit/returnOnSelectedRule', `${p('a')}<hr>${p()}${z}`, [at(1, 0), key('Backspace'), key('Enter')]),
    edit('ruleEdit/backspaceAfterFirstRule', `<hr>${p('ab')}`, [at(0, 0), key('Backspace')]),
    edit('ruleEdit/backspaceTwoRules', `${p('a')}<hr><hr>${p('b')}`, [at(1, 0), key('Backspace'), key('Backspace')]),
    edit('ruleEdit/backspaceAfterRuleInQuote', `${q(p('a'), '<hr>', p('b'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('ruleEdit/backspaceListItemAfterRule', `${p('a')}<hr>${ul('b')}${z}`, [at(1, 0), key('Backspace')]),
    edit('ruleEdit/backspaceHeadingAfterRule', `${p('a')}<hr><h2>b</h2>${z}`, [at(1, 0), key('Backspace')]),
    edit('ruleEdit/deleteBeforeRule', `${p('ab')}<hr>${p('c')}`, [at(0, 2), key('Delete')]),
    edit('ruleEdit/selectionOverRule', `${p('ab')}<hr>${p('cd')}`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('ruleEdit/returnBeforeRule', `${p('ab')}<hr>${p('c')}`, [at(0, 2), key('Enter')]),
    // Rules: the input rule
    edit('ruleEdit/inputRule', `${p('x')}${p()}`, [at(1, 0), keys('---y')]),
    edit('ruleEdit/inputRuleKeepsText', `${p('x')}${p('tail')}`, [at(1, 0), keys('---')]),
    edit('ruleEdit/inputRuleUnderscores', `${p('x')}${p()}`, [at(1, 0), keys('___ y')]),
    edit('ruleEdit/inputRuleStars', `${p('x')}${p()}`, [at(1, 0), keys('*** y')]),
    edit('ruleEdit/inputRuleInHeading', `<h2>ab</h2>${z}`, [at(0, 0), keys('---')]),
    edit('ruleEdit/inputRuleInQuote', `${q(p())}${z}`, [at(0, 0), keys('---y')]),
    edit('ruleEdit/inputRuleInCodeDoesNothing', `${code()}${z}`, [at(0, 0), keys('---')]),
    edit('ruleEdit/inputRuleMidLineDoesNothing', p('ab'), [at(0, 2), keys('---')]),
    edit('ruleEdit/inputRuleUndoneByBackspace', `${p('x')}${p()}`, [at(1, 0), keys('---'), key('Backspace'), keys('y')]),
    edit('ruleEdit/returnAfterUnderscores', `${p('x')}${p('___')}${z}`, [at(1, 3), key('Enter')]),

    // Paste
    edit('blockPaste/quoteIntoEmptyParagraph', `${p('a')}${p()}`, [at(1, 0), html('<blockquote><p>q</p><p>r</p></blockquote>')]),
    edit('blockPaste/codeIntoEmptyParagraph', `${p('a')}${p()}`, [at(1, 0), html('<pre><code>x\n\ty</code></pre>')]),
    edit('blockPaste/quoteBetweenParagraphs', p('ab'), [at(0, 1), html('<p>x</p><blockquote><p>q</p></blockquote><p>y</p>')]),
    edit('blockPaste/codeBetweenParagraphs', p('ab'), [at(0, 1), html('<p>x</p><pre><code>c\nd</code></pre><p>y</p>')]),
    edit('blockPaste/ruleBetweenParagraphs', p('ab'), [at(0, 1), html('<p>x</p><hr><p>y</p>')]),
    edit('blockPaste/intoQuote', `${q(p('ab'))}${z}`, [at(0, 1), html('<p>x</p><p>y</p>')]),
    edit('blockPaste/markdownQuoteAndRule', `${p('a')}${p()}`, [at(1, 0), text('> q\n\n---\n\nb')]),
  ];
}

/**
 * Text alignment (171-4): the stored forms the web writes, which iOS opens editable, and
 * forms it would not write, which stay read-only. TextAlign covers paragraphs and headings
 * (`RichTextEditor.tsx`), wherever they are; it writes `left` too, since it has no default.
 */
function alignment() {
  const c = (tag, value = 'center') => `<${tag} style="text-align: ${value};">`;
  return [
    editor('alignForm/leftIsWritten', `${c('p', 'left')}a</p>`, 'editable'),
    editor('alignForm/everyValueInOneNote', `${c('h1', 'left')}a</h1>${c('h2', 'center')}b</h2>${c('h3', 'right')}c</h3>${c('p', 'justify')}d</p>`, 'editable'),
    editor('alignForm/emptyParagraph', `<p>a</p>${c('p')}</p>`, 'editable'),
    editor('alignForm/emptyHeadingLast', `${c('h2', 'right')}</h2>`, 'editable'),
    editor('alignForm/inQuote', `<blockquote>${c('p', 'justify')}a</p>${c('h2')}h</h2></blockquote><p></p>`, 'editable'),
    editor('alignForm/inListItem', `<ol><li>${c('p', 'right')}a</p><ol><li>${c('p')}b</p></li></ol></li></ol><p></p>`, 'editable'),
    editor('alignForm/listItemLast', `<ul><li>${c('p')}a</p></li></ul>`, 'editable'),
    editor('alignForm/withMarksAndBreaks', `${c('p')}<strong>a</strong><br><em>b</em></p>`, 'editable'),
    editor('alignForm/codeDropsIt', `<pre style="text-align: center;"><code>a</code></pre><p></p>`, 'editable'),
    editor('alignForm/listItemDropsIt', `<ul><li style="text-align: center;"><p>a</p></li></ul><p></p>`, 'editable'),
    editor('alignForm/upperCaseDropped', '<p style="text-align: CENTER;">a</p>', 'editable'),
    imported('alignForm/importNoSpace', '<p style="text-align:center">a</p>', 'editable'),
    imported('alignForm/importUpperCase', '<h2 style="TEXT-ALIGN: Right">a</h2><p></p>', 'editable'),
    imported('alignForm/importOnCode', '<pre style="text-align: center;"><code>a</code></pre><p></p>', 'editable'),
    imported('alignForm/importOnListItem', '<ul><li style="text-align: center;"><p>a</p></li></ul><p></p>', 'editable'),
    verbatim('alignForm/noSpace', '<p style="text-align:center;">a</p>', 'textAlign'),
    verbatim('alignForm/noSemicolon', '<p style="text-align: center">a</p>', 'textAlign'),
    verbatim('alignForm/upperCaseValue', '<p style="text-align: CENTER;">a</p>', 'textAlign'),
    verbatim('alignForm/start', '<p style="text-align: start;">a</p>', 'textAlign'),
    verbatim('alignForm/twoDeclarations', '<p style="text-align: center; color: red;">a</p>', 'textAlign'),
    verbatim('alignForm/withClass', '<p style="text-align: center;" class="x">a</p>', 'notStoredForm'),
    verbatim('alignForm/onRule', '<p>a</p><hr style="text-align: center;"><p>b</p>', 'attribute'),
  ];
}

/**
 * Long list items (171-4): an item that holds more than one paragraph, or a block after
 * its first paragraph (a quote, a code block, a rule or a heading). The web's schema is
 * `paragraph block*` for an item; these are the forms its editor writes. A list inside a
 * quote inside an item stays read-only (`listItemContent`).
 */
function longItems() {
  const ul = (...items) => `<ul>${items.join('')}</ul>`;
  const li = (...blocks) => `<li>${blocks.join('')}</li>`;
  const p = (content = '') => `<p>${content}</p>`;
  const tl = (...items) => `<ul data-type="taskList">${items.join('')}</ul>`;
  const t = (checked, ...blocks) => `<li data-checked="${checked}" data-type="taskItem"><label><input type="checkbox"${checked ? ' checked=""' : ''} disabled=""><span></span></label><div>${blocks.join('')}</div></li>`;
  const z = p();
  return [
    editor('longForm/twoParagraphs', `${ul(li(p('a'), p('b')))}${z}`, 'editable'),
    editor('longForm/threeParagraphsInSecondItem', `${ul(li(p('a')), li(p('b'), p('c'), p('d')))}${z}`, 'editable'),
    editor('longForm/emptySecondParagraph', `${ul(li(p('a'), p()))}${z}`, 'editable'),
    editor('longForm/headingAfter', `${ul(li(p('a'), '<h2>h</h2>'))}${z}`, 'editable'),
    editor('longForm/codeAfter', `${ul(li(p('a'), '<pre><code>c\nd</code></pre>'))}${z}`, 'editable'),
    editor('longForm/ruleAfter', `${ul(li(p('a'), '<hr>', p('b')))}${z}`, 'editable'),
    editor('longForm/ruleLast', `${ul(li(p('a'), '<hr>'))}${z}`, 'editable'),
    editor('longForm/quoteAfter', `${ul(li(p('a'), `<blockquote>${p('q')}${p('r')}</blockquote>`))}${z}`, 'editable'),
    editor('longForm/quoteInQuote', `${ul(li(p('a'), `<blockquote>${p('q')}<blockquote>${p('r')}</blockquote></blockquote>`))}${z}`, 'editable'),
    editor('longForm/codeInQuote', `${ul(li(p('a'), `<blockquote><pre><code>c</code></pre></blockquote>`))}${z}`, 'editable'),
    editor('longForm/paragraphBetweenLists', `${ul(li(p('a'), ul(li(p('b'))), p('c'), ul(li(p('d')))))}${z}`, 'editable'),
    editor('longForm/orderedItem', `<ol>${li(p('a'), p('b'))}</ol>${z}`, 'editable'),
    editor('longForm/taskItem', `${tl(t(true, p('a'), p('b')))}${z}`, 'editable'),
    editor('longForm/nestedTaskItem', `${tl(t(false, p('a'), tl(t(true, p('b'), '<pre><code>c</code></pre>'))))}${z}`, 'editable'),
    editor('longForm/inAQuote', `<blockquote>${ul(li(p('a'), p('b')))}</blockquote>${z}`, 'editable'),
    editor('longForm/alignedSecondParagraph', `${ul(li(p('a'), '<p style="text-align: center;">b</p>'))}${z}`, 'editable'),
    editor('longForm/marksAndLinks', `${ul(li(p('a'), p('<strong>b</strong><br><a target="_blank" rel="noopener noreferrer nofollow" href="https://example.com">c</a>')))}${z}`, 'editable'),
    editor('longForm/lastBlockOfTheNote', ul(li(p('a'), p('b'))), 'editable'),
    // What stays read-only: a list in a quote in an item, and an item that does not start
    // with a paragraph. The web loads the second kind but its own commands never make it.
    editor('longForm/listInQuoteInItem', `${ul(li(p('a'), `<blockquote>${ul(li(p('b')))}</blockquote>`))}${z}`, 'listItemContent'),
    editor('longForm/taskListInQuoteInItem', `${ul(li(p('a'), `<blockquote>${p('q')}${tl(t(false, p('b')))}</blockquote>`))}${z}`, 'listItemContent'),
    imported('longForm/headingFirst', `${ul(li('<h2>h</h2>', p('a')))}${z}`, 'listItemContent'),
    imported('longForm/ruleFirst', `${ul(li('<hr>', p('a')))}${z}`, 'listItemContent'),
    imported('longForm/emptyItem', `${ul(li())}${z}`, 'listItemContent'),
  ];
}

/**
 * Editing long items (171-4): the keys, the commands, the input rules and paste in a
 * paragraph or block after an item's first paragraph, and next to one.
 */
/** Long items, from the review of PR #393: edits over selections that end in a long item,
 *  and other places where an item's blocks meet older code. Each letter is the review's. */
function longItemReviewEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const keys = (value) => ({ typeKeys: value });
  const command = (name) => ({ command: name });
  const html = (text) => ({ pasteHTML: text });
  const text = (value) => ({ pasteText: value });
  const ul = (...items) => `<ul>${items.join('')}</ul>`;
  const ol = (...items) => `<ol>${items.join('')}</ol>`;
  const li = (...blocks) => `<li>${blocks.join('')}</li>`;
  const p = (content = '') => `<p>${content}</p>`;
  const q = (...blocks) => `<blockquote>${blocks.join('')}</blockquote>`;
  const z = p();
  const intoLong = `${p('xy')}${ul(li(p('a'), p('b')))}${z}`;
  const intoShort = `${p('xy')}${ul(li(p('a')), li(p('b')))}${z}`;
  const intoNested = `${ul(li(p('ab'), ul(li(p('cd'), p('e')))))}${z}`;
  return [
    // A: a selection that ends in a long item's first paragraph, replaced
    edit('longReview/typeOverSelectionIntoLongItem', intoLong, [select([0, 1], [1, 1]), keys('z')]),
    edit('longReview/pasteTextOverSelectionIntoLongItem', intoLong, [select([0, 1], [1, 1]), text('q')]),
    edit('longReview/pasteHTMLOverSelectionIntoLongItem', intoLong, [select([0, 1], [1, 1]), html('<p>q</p>')]),
    edit('longReview/shiftReturnOverSelectionIntoLongItem', intoLong, [select([0, 1], [1, 1]), key('Shift-Enter')]),
    edit('longReview/quoteMarkOverSelectionIntoLongItem', intoLong, [select([0, 1], [1, 1]), keys('"')]),
    edit('longReview/typeOverSelectionIntoNestedLongItem', intoNested, [select([0, 1], [1, 1]), keys('z')]),
    edit('longReview/backspaceOverSelectionIntoNestedLongItem', intoNested, [select([0, 1], [1, 1]), key('Backspace')]),
    // A, should not fire
    edit('longReview/typeOverSelectionInFirstParagraph', `${ul(li(p('abc'), p('d')))}${z}`, [select([0, 1], [0, 2]), keys('z')]),
    edit('longReview/typeOverSelectionInSecondParagraph', `${ul(li(p('a'), p('bcd')))}${z}`, [select([1, 1], [1, 2]), keys('z')]),
    edit('longReview/typeOverSelectionIntoShortItem', intoShort, [select([0, 1], [1, 1]), keys('z')]),
    edit('longReview/pasteTextOverSelectionIntoShortItem', intoShort, [select([0, 1], [1, 1]), text('q')]),
    // B(i): from the start of a list into the first item's own later paragraph
    edit('longReview/backspaceFromListStartIntoOwnParagraph', `${ul(li(p('ab'), p('cd'), p('e')), li(p('f')))}${z}`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('longReview/typeFromListStartIntoOwnParagraph', `${ul(li(p('ab'), p('cd'), p('e')), li(p('f')))}${z}`, [select([0, 0], [1, 1]), keys('z')]),
    // B(ii): from the start of an item's second paragraph into the next item
    edit('longReview/backspaceFromSecondParagraphStartIntoNextItem', `${ul(li(p('a'), p('b')), li(p('cd')))}${z}`, [select([1, 0], [2, 1]), key('Backspace')]),
    edit('longReview/backspaceFromParagraphStartIntoSecondParagraph', `${p('xy')}${ul(li(p('a'), p('bc')))}${z}`, [select([0, 0], [2, 1]), key('Backspace')]),
    edit('longReview/backspaceFromListStartIntoLaterItemSecondParagraph', `${ul(li(p('ab')), li(p('c'), p('de')))}${z}`, [select([0, 0], [2, 1]), key('Backspace')]),
    // B, should not fire
    edit('longReview/backspaceFromListStartIntoNextShortItem', `${ul(li(p('ab')), li(p('cd')))}${z}`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('longReview/backspaceFromNoteStartIntoParagraph', `${p('ab')}${p('cd')}`, [select([0, 0], [1, 1]), key('Backspace')]),
    // G: Return over a whole long item
    edit('longReview/returnOverWholeLongItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [select([0, 0], [1, 1]), key('Enter')]),
    edit('longReview/returnOverWholeLastLongItem', `${ul(li(p('c')), li(p('a'), p('b')))}${z}`, [select([1, 0], [2, 1]), key('Enter')]),
    edit('longReview/backspaceOverWholeLongItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('longReview/typeOverWholeLongItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [select([0, 0], [1, 1]), keys('x')]),
    edit('longReview/returnOverWholeItemInQuote', `${q(p('a'), p('b'))}${z}`, [select([0, 0], [0, 1]), key('Enter')]),
    edit('longReview/returnOverWholeLastParagraphOfItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [select([1, 0], [1, 1]), key('Enter')]),
    edit('longReview/returnOverWholeLongItemWithNestedList', `${ul(li(p('a'), p('b'), ul(li(p('n')))), li(p('c')))}${z}`, [select([0, 0], [1, 1]), key('Enter')]),
    edit('longReview/backspaceOverWholeItemIntoItsHeading', `${ul(li(p('a'), '<h2>h</h2>'), li(p('c')))}${z}`, [select([0, 0], [1, 1]), key('Backspace')]),
    edit('longReview/returnInEmptyItemSelectingNothing', `${ul(li(p('a')), li(p()), li(p('c')))}${z}`, [at(1, 0), key('Enter')]),
    // G, should not fire
    edit('longReview/returnOverPartOfFirstParagraph', `${ul(li(p('ab'), p('c')), li(p('d')))}${z}`, [select([0, 0], [0, 1]), key('Enter')]),
    edit('longReview/returnOverWholeShortItem', `${ul(li(p('a')), li(p('c')))}${z}`, [select([0, 0], [0, 1]), key('Enter')]),
    // C
    edit('longReview/backspaceIntoLongItemOfNextList', `${ul(li(p('a')))}${ol(li(p('xy'), p('z')), li(p('w')))}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('longReview/backspaceIntoItemWithNestedListOfNextList', `${ul(li(p('a')))}${ol(li(p('xy'), ul(li(p('n')))), li(p('w')))}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),
    // D
    edit('longReview/deleteBeforeListStartingWithNestedItem', `${ul(li(p('a')))}${ol(li(p('b'), ul(li(p('n')))), li(p('d')))}${z}`, [at(0, 1), key('Delete')]),
    edit('longReview/deleteBeforeListStartingWithLongItem', `${ul(li(p('a')))}${ol(li(p('b'), p('c')), li(p('d')))}${z}`, [at(0, 1), key('Delete')]),
    // E
    edit('longReview/backspaceAfterQuoteEndingInLongItem', `${q(ul(li(p('a'), p('b'))))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterListEndingInQuoteInItem', `${ul(li(p('a'), q(p('b'))))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterQuoteEndingInItemWithHeading', `${q(ul(li(p('a'), '<h2>b</h2>')))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterListEndingInQuotedHeadingInItem', `${ul(li(p('a'), q('<h2>b</h2>')))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterListEndingInQuoteInItemInQuote', `${q(ul(li(p('a'), q(p('b')))), p('c'))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterListEndingInQuotedCodeInItem', `${ul(li(p('a'), q('<pre><code>b</code></pre>')))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterLongItemInQuote', `${q(ul(li(p('a'), p('b'))), p('c'))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceAfterShortItemInQuote', `${q(ul(li(p('a'))), p('c'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longReview/backspaceAfterLongItem', `${ul(li(p('a'), p('b')))}${p('c')}`, [at(2, 0), key('Backspace')]),
    // Second review: 1
    edit('longReview/backspaceAfterQuoteInItem', `${ul(li(p('a'), q(p('b')), p('c')))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceEmptyAfterQuoteInItem', `${ul(li(p('a'), q(p('b')), p()))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longReview/backspaceTwiceEmptyAfterQuoteInItem', `${ul(li(p('a'), q(p('b')), p()))}${z}`, [at(2, 0), key('Backspace'), key('Backspace')]),
    edit('longReview/returnThenBackspaceInQuoteInItem', `${ul(li(p('a'), q(p('b'))))}${z}`, [at(1, 1), key('Enter'), key('Enter'), key('Backspace')]),
    // Second review: 2
    edit('longReview/backspaceFromParagraphStartToEndOfMiddleBlock', `${p('xy')}${ul(li(p('a'), p('bc'), p('d')))}${z}`, [select([0, 0], [2, 2]), key('Backspace')]),
    edit('longReview/backspaceIntoMiddleBlockOfItem', `${p('xy')}${ul(li(p('a'), p('bc'), p('d')))}${z}`, [select([0, 1], [2, 1]), key('Backspace')]),
    edit('longReview/typeIntoMiddleBlockOfItem', `${p('xy')}${ul(li(p('a'), p('bc'), p('d')))}${z}`, [select([0, 1], [2, 1]), keys('z')]),
    edit('longReview/typeIntoSecondBlockBeforeNestedList', `${p('xy')}${ul(li(p('a'), p('bc'), ul(li(p('n')))))}${z}`, [select([0, 1], [2, 1]), keys('z')]),
    edit('longReview/backspaceFromParagraphStartToEndOfBlockBeforeNestedList', `${p('xy')}${ul(li(p('a'), p('bc'), ul(li(p('n')))))}${z}`, [select([0, 0], [2, 2]), key('Backspace')]),
    // Second review: 3
    edit('longReview/quoteFromParagraphToNestedListAfterBlock', `${p('x')}${ul(li(p('a'), p('b'), ul(li(p('n')))))}${z}`, [select([0, 0], [3, 1]), command('blockquote')]),
    edit('longReview/quoteFromNestedListAfterBlockToParagraph', `${ul(li(p('a'), p('b'), ul(li(p('n')))))}${p('y')}`, [select([2, 0], [3, 1]), command('blockquote')]),
    // Second review: 5
    edit('longReview/deleteEndOfQuoteInItemBeforeNextItem', `${ul(li(p('a'), q(p('b'))), li(p('c')))}${z}`, [at(1, 1), key('Delete')]),
    // H
    edit('longReview/pasteItemWithLooseText', p('z'), [at(0, 1), html('<p>q</p><ul><li><p>a</p>text</li></ul>')]),
    edit('longReview/pasteItemWithDivs', p('z'), [at(0, 1), html('<p>q</p><ul><li><div>a</div><div>b</div></li></ul>')]),
    // I, J
    edit('longReview/quoteOverSecondParagraphAndParagraphAfter', `${ul(li(p('a'), p('b')))}${p('c')}`, [select([1, 0], [2, 1]), command('blockquote')]),
    edit('longReview/quoteOverParagraphAndLongItem', `${p('x')}${ul(li(p('a'), p('b')))}${z}`, [select([0, 0], [2, 1]), command('blockquote')]),
    edit('longReview/bulletOverSecondParagraphAndParagraphAfter', `${ul(li(p('a'), p('b')))}${p('c')}`, [select([1, 0], [2, 1]), command('bulletList')]),
    edit('longReview/orderedOverSecondParagraphAndParagraphAfter', `${ul(li(p('a'), p('b')))}${p('c')}`, [select([1, 0], [2, 1]), command('orderedList')]),
    edit('longReview/bulletOverWholeLongItemAndParagraphAfter', `${ul(li(p('a'), p('b')))}${p('c')}`, [select([0, 0], [2, 1]), command('bulletList')]),
    edit('longReview/orderedOverWholeLongItemAndParagraphAfter', `${ul(li(p('a'), p('b')))}${p('c')}`, [select([0, 0], [2, 1]), command('orderedList')]),
    edit('longReview/quoteOverSecondParagraphAndNextItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [select([1, 0], [2, 1]), command('blockquote')]),
    edit('longReview/quoteOverTwoBlocksOfOneItem', `${ul(li(p('a'), p('b'), p('c')))}${z}`, [select([1, 0], [2, 1]), command('blockquote')]),
    // F
    edit('longReview/deleteEndOfQuoteBeforeNestedList', `${ul(li(p('a'), q(p('b')), ul(li(p('c')))))}${z}`, [at(1, 1), key('Delete')],
      { stored: `${ul(li(p('a'), q(p('b')), ul(li(p('c')))))}${z}`, why: 'The web moves the nested list into the quote inside the item, which the editor cannot hold. iOS leaves the note as it is.', reason: 'outsideSubset' }),
    // M
    edit('longReview/pasteOnParkedRuleBeforeEmptyLast', `${p('a')}<hr>${p()}${p()}`, [at(1, 0), key('Backspace'), text('x')]),
    edit('longReview/pasteHTMLOnParkedRuleBeforeEmptyLast', `${p('a')}<hr>${p()}${p()}`, [at(1, 0), key('Backspace'), html('<p>x</p><p>y</p>')]),
  ];
}

function longItemEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const keys = (value) => ({ typeKeys: value });
  const command = (name) => ({ command: name });
  const html = (text) => ({ pasteHTML: text });
  const text = (value) => ({ pasteText: value });
  const ul = (...items) => `<ul>${items.join('')}</ul>`;
  const li = (...blocks) => `<li>${blocks.join('')}</li>`;
  const p = (content = '') => `<p>${content}</p>`;
  const q = (...blocks) => `<blockquote>${blocks.join('')}</blockquote>`;
  const code = (content = '') => `<pre><code>${content}</code></pre>`;
  const tl = (...items) => `<ul data-type="taskList">${items.join('')}</ul>`;
  const t = (checked, ...blocks) => `<li data-checked="${checked}" data-type="taskItem"><label><input type="checkbox"${checked ? ' checked=""' : ''} disabled=""><span></span></label><div>${blocks.join('')}</div></li>`;
  const z = p();
  const two = `${ul(li(p('a'), p('b')))}${z}`;
  return [
    // Return
    edit('longEdit/returnMiddleOfSecondParagraph', `${ul(li(p('a'), p('bc')))}${z}`, [at(1, 1), key('Enter')]),
    edit('longEdit/returnEndOfSecondParagraph', two, [at(1, 1), key('Enter'), keys('x')]),
    edit('longEdit/returnStartOfSecondParagraph', two, [at(1, 0), key('Enter')]),
    edit('longEdit/returnMiddleOfFirstParagraph', `${ul(li(p('ab'), p('c')))}${z}`, [at(0, 1), key('Enter')]),
    edit('longEdit/returnEndOfFirstParagraph', two, [at(0, 1), key('Enter')]),
    edit('longEdit/returnInEmptyLastParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), key('Enter')]),
    edit('longEdit/returnInEmptyLastParagraphOfMiddleItem', `${ul(li(p('a'), p()), li(p('c')))}${z}`, [at(1, 0), key('Enter')]),
    edit('longEdit/returnInEmptyLastParagraphOfNestedItem', `${ul(li(p('a'), ul(li(p('b'), p()))))}${z}`, [at(2, 0), key('Enter')]),
    edit('longEdit/returnInEmptyMiddleParagraph', `${ul(li(p('a'), p(), p('c')))}${z}`, [at(1, 0), key('Enter')]),
    edit('longEdit/returnInSecondParagraphOfTaskItem', `${tl(t(true, p('a'), p('bc')))}${z}`, [at(1, 1), key('Enter')]),
    edit('longEdit/returnInEmptyLastParagraphOfTaskItem', `${tl(t(true, p('a'), p()))}${z}`, [at(1, 0), key('Enter')]),
    edit('longEdit/returnEndOfHeading', `${ul(li(p('a'), '<h2>h</h2>'))}${z}`, [at(1, 1), key('Enter'), keys('x')]),
    edit('longEdit/returnMiddleOfHeading', `${ul(li(p('a'), '<h2>hi</h2>'))}${z}`, [at(1, 1), key('Enter')]),
    edit('longEdit/returnInCode', `${ul(li(p('a'), code('c')))}${z}`, [at(1, 1), key('Enter'), keys('d')]),
    edit('longEdit/returnInQuote', `${ul(li(p('a'), q(p('bc'))))}${z}`, [at(1, 1), key('Enter')]),
    edit('longEdit/returnInEmptyLastParagraphOfQuote', `${ul(li(p('a'), q(p('b'), p())))}${z}`, [at(2, 0), key('Enter')]),
    edit('longEdit/returnInSecondParagraphBeforeNestedList', `${ul(li(p('a'), p('bc'), ul(li(p('d')))))}${z}`, [at(1, 1), key('Enter')]),
    edit('longEdit/returnInParagraphAfterNestedList', `${ul(li(p('a'), ul(li(p('b'))), p('cd')))}${z}`, [at(2, 1), key('Enter')]),
    edit('longEdit/returnOverSelectionAcrossParagraphs', `${ul(li(p('ab'), p('cd')))}${z}`, [select([0, 1], [1, 1]), key('Enter')]),
    // Backspace
    edit('longEdit/backspaceStartOfSecondParagraph', two, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfItemAfterLongItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfLongItem', two, [at(0, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfNestedLongItem', `${ul(li(p('a'), ul(li(p('b'), p('c')))))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceParagraphAfterLongItem', `${ul(li(p('a'), p('b')))}${p('c')}`, [at(2, 0), key('Backspace')]),
    edit('longEdit/backspaceParagraphAfterNestedListInItem', `${ul(li(p('a'), ul(li(p('b'))), p('c')))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfHeading', `${ul(li(p('a'), '<h2>h</h2>'))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfCode', `${ul(li(p('a'), code('c')))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceAfterRule', `${ul(li(p('a'), '<hr>', p('b')))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/returnOnSelectedRuleAtEndOfNote', ul(li(p('a'), '<hr>', p())), [at(1, 0), key('Backspace'), key('Enter')]),
    edit('longEdit/backspaceTwiceAfterRuleAtEndOfNote', ul(li(p('a'), '<hr>', p())), [at(1, 0), key('Backspace'), key('Backspace')]),
    edit('longEdit/returnOnSelectedRuleInItem', `${ul(li(p('a'), '<hr>', p()))}${z}`, [at(1, 0), key('Backspace'), key('Enter')]),
    edit('longEdit/backspaceTwiceAfterRuleInItem', `${ul(li(p('a'), '<hr>', p()))}${z}`, [at(1, 0), key('Backspace'), key('Backspace')]),
    edit('longEdit/backspaceStartOfQuote', `${ul(li(p('a'), q(p('b'))))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfSecondQuotedParagraph', `${ul(li(p('a'), q(p('b'), p('c'))))}${z}`, [at(2, 0), key('Backspace')]),
    edit('longEdit/backspaceEmptySecondParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceStartOfSecondParagraphOfTaskItem', `${tl(t(true, p('a'), p('b')))}${z}`, [at(1, 0), key('Backspace')]),
    edit('longEdit/backspaceOverSelectionIntoNextItem', `${ul(li(p('a'), p('bc')), li(p('de')))}${z}`, [select([1, 1], [2, 1]), key('Backspace')]),
    edit('longEdit/backspaceOverSelectionFromParagraphIntoItem', `${p('xy')}${ul(li(p('a'), p('b')))}${z}`, [select([0, 1], [1, 1]), key('Backspace')]),
    // Delete
    edit('longEdit/deleteEndOfFirstParagraph', two, [at(0, 1), key('Delete')]),
    edit('longEdit/deleteEndOfSecondParagraphBeforeItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [at(1, 1), key('Delete')]),
    edit('longEdit/deleteEndOfSecondParagraphBeforeParagraph', `${ul(li(p('a'), p('b')))}${p('c')}`, [at(1, 1), key('Delete')]),
    edit('longEdit/deleteEndOfSecondParagraphBeforeNestedList', `${ul(li(p('a'), p('b'), ul(li(p('c')))))}${z}`, [at(1, 1), key('Delete')]),
    edit('longEdit/deleteEndOfNestedItemBeforeParagraph', `${ul(li(p('a'), ul(li(p('b'))), p('c')))}${z}`, [at(1, 1), key('Delete')]),
    edit('longEdit/deleteEndOfSecondParagraphBeforeRule', `${ul(li(p('a'), p('b'), '<hr>'))}${z}`, [at(1, 1), key('Delete')]),
    edit('longEdit/deleteEndOfItemBeforeCode', `${ul(li(p('a'), code('c')))}${z}`, [at(0, 1), key('Delete')]),
    // Tab and Shift-Tab
    edit('longEdit/tabInItemAfterLongItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [at(2, 0), key('Tab')]),
    edit('longEdit/tabInSecondParagraph', `${ul(li(p('a')), li(p('b'), p('c')))}${z}`, [at(2, 0), key('Tab')]),
    edit('longEdit/tabInFirstParagraph', `${ul(li(p('a')), li(p('b'), p('c')))}${z}`, [at(1, 0), key('Tab')]),
    edit('longEdit/tabInFirstItemDoesNothing', two, [at(1, 0), key('Tab')]),
    edit('longEdit/shiftTabInSecondParagraph', two, [at(1, 0), key('Shift-Tab')]),
    edit('longEdit/shiftTabInFirstParagraph', two, [at(0, 0), key('Shift-Tab')]),
    edit('longEdit/shiftTabNestedLongItem', `${ul(li(p('a'), ul(li(p('b'), p('c')))))}${z}`, [at(1, 0), key('Shift-Tab')]),
    edit('longEdit/shiftTabNestedLongItemFromSecond', `${ul(li(p('a'), ul(li(p('b'), p('c')))))}${z}`, [at(2, 0), key('Shift-Tab')]),
    edit('longEdit/shiftTabNestedItemBeforeParagraph', `${ul(li(p('a'), ul(li(p('b'))), p('c')))}${z}`, [at(1, 0), key('Shift-Tab')]),
    // List commands
    edit('longEdit/bulletOffFromFirstParagraph', two, [at(0, 0), command('bulletList')]),
    edit('longEdit/bulletOffFromSecondParagraph', two, [at(1, 0), command('bulletList')]),
    edit('longEdit/orderedFromSecondParagraph', two, [at(1, 0), command('orderedList')]),
    edit('longEdit/checklistFromFirstParagraph', two, [at(0, 0), command('taskList')]),
    edit('longEdit/bulletOffFromHeading', `${ul(li(p('a'), '<h2>h</h2>'))}${z}`, [at(1, 0), command('bulletList')]),
    edit('longEdit/bulletInQuoteInItem', `${ul(li(p('a'), q(p('b'))))}${z}`, [at(1, 0), command('bulletList')],
      { stored: `${ul(li(p('a'), q(p('b'))))}${z}`, why: 'The web makes a list inside the quote inside the item, which the editor cannot hold. iOS leaves the quote as it is.', reason: 'outsideSubset' }),
    edit('longEdit/bulletOverSelectionAcrossParagraphs', `${p('x')}${ul(li(p('a'), p('b')))}${z}`, [select([0, 0], [2, 1]), command('bulletList')]),
    // Block commands
    edit('longEdit/headingOnSecondParagraph', two, [at(1, 0), command('heading2')]),
    edit('longEdit/headingOnFirstParagraph', two, [at(0, 0), command('heading2')]),
    edit('longEdit/paragraphOnHeading', `${ul(li(p('a'), '<h2>h</h2>'))}${z}`, [at(1, 0), command('paragraph')]),
    edit('longEdit/quoteOnSecondParagraph', two, [at(1, 0), command('blockquote')]),
    edit('longEdit/quoteOnFirstParagraphOfLongItem', two, [at(0, 0), command('blockquote')]),
    edit('longEdit/quoteOffInItem', `${ul(li(p('a'), q(p('b'))))}${z}`, [at(1, 0), command('blockquote')]),
    edit('longEdit/codeOnSecondParagraph', two, [at(1, 0), command('codeBlock')]),
    edit('longEdit/codeOnFirstParagraphOfLongItem', two, [at(0, 0), command('codeBlock')]),
    edit('longEdit/codeOffInItem', `${ul(li(p('a'), code('c')))}${z}`, [at(1, 0), command('codeBlock')]),
    edit('longEdit/ruleInSecondParagraph', `${ul(li(p('a'), p('bc')))}${z}`, [at(1, 1), command('horizontalRule')]),
    edit('longEdit/ruleAtEndOfFirstParagraph', `${ul(li(p('ab')))}${z}`, [at(0, 2), command('horizontalRule'), keys('x')]),
    edit('longEdit/ruleInMiddleOfItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), command('horizontalRule')]),
    edit('longEdit/ruleInTaskItem', `${tl(t(false, p('ab')))}${z}`, [at(0, 2), command('horizontalRule')]),
    edit('longEdit/ruleAtStartOfItem', `${ul(li(p('ab')))}${z}`, [at(0, 0), command('horizontalRule')]),
    edit('longEdit/ruleInEmptyItem', `${ul(li(p()))}${z}`, [at(0, 0), command('horizontalRule')]),
    edit('longEdit/ruleAtEndOfFirstParagraphBeforeSecond', two, [at(0, 1), command('horizontalRule')]),
    edit('longEdit/ruleAtEndOfLastParagraphBeforeNextItem', `${ul(li(p('a'), p('b')), li(p('c')))}${z}`, [at(1, 1), command('horizontalRule')]),
    edit('longEdit/ruleInEmptySecondParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), command('horizontalRule')]),
    edit('longEdit/ruleAtStartOfSecondParagraph', two, [at(1, 0), command('horizontalRule')]),
    edit('longEdit/ruleRuleBeforeTextInFirstParagraph', `${ul(li(p('x')))}${z}`, [at(0, 0), keys('---')]),
    edit('longEdit/centerSecondParagraph', two, [at(1, 0), command('alignCenter')]),
    // Input rules
    edit('longEdit/quoteRuleInSecondParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), keys('> q')]),
    edit('longEdit/codeRuleInSecondParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), keys('``` q')]),
    edit('longEdit/ruleRuleInSecondParagraph', `${ul(li(p('a'), p()))}${z}`, [at(1, 0), keys('---x')]),
    edit('longEdit/quoteRuleInFirstParagraph', `${ul(li(p()))}${z}`, [at(0, 0), keys('> q')]),
    edit('longEdit/codeRuleInFirstParagraph', `${ul(li(p()))}${z}`, [at(0, 0), keys('``` q')]),
    edit('longEdit/ruleRuleInFirstParagraph', `${ul(li(p()))}${z}`, [at(0, 0), keys('---x')]),
    // Paste
    edit('longEdit/pasteParagraphsIntoSecondParagraph', two, [at(1, 1), html('<p>x</p><p>y</p>')]),
    edit('longEdit/pasteTextLinesIntoSecondParagraph', two, [at(1, 1), text('x\ny')]),
    edit('longEdit/pasteHeadingIntoSecondParagraph', two, [at(1, 1), html('<h2>x</h2><p>y</p>')]),
    edit('longEdit/pasteListIntoSecondParagraph', two, [at(1, 1), html('<ul><li><p>x</p></li></ul>')]),
    edit('longEdit/pasteLongItem', p('z'), [at(0, 1), html('<ul><li><p>x</p><p>y</p></li></ul>')]),
    edit('longEdit/pasteItemWithHeadingIntoParagraph', p('z'), [at(0, 1), html('<p>q</p><ul><li><p>x</p><h2>h</h2></li></ul>')]),
    edit('longEdit/pasteItemWithCodeIntoParagraph', p('z'), [at(0, 1), html('<p>q</p><ul><li><p>x</p><pre><code>c</code></pre></li></ul>')]),
    edit('longEdit/pasteItemWithHeadingIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>q</p><ul><li><p>x</p><h2>h</h2></li></ul>')]),
    edit('longEdit/pasteItemWithCodeIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>q</p><ul><li><p>x</p><pre><code>c</code></pre></li></ul>')]),
    edit('longEdit/pasteItemWithQuoteIntoParagraph', p('z'), [at(0, 1), html('<p>q</p><ul><li><p>x</p><blockquote><p>y</p></blockquote></li></ul>')]),
    edit('longEdit/pasteItemWithRuleIntoParagraph', p('z'), [at(0, 1), html('<p>q</p><ul><li><p>x</p><hr><p>y</p></li></ul>')]),
    edit('longEdit/pasteItemWithQuoteIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>q</p><ul><li><p>x</p><blockquote><p>y</p></blockquote></li></ul>')]),
    edit('longEdit/pasteHeadingIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><h2>h</h2><p>y</p>')]),
    edit('longEdit/pasteQuoteIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><blockquote><p>q</p></blockquote><p>y</p>')]),
    edit('longEdit/pasteRuleIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><hr><p>y</p>')]),
    edit('longEdit/pasteCodeIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><pre><code>c</code></pre><p>y</p>')]),
    edit('longEdit/pasteParagraphThenListIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><ul><li><p>y</p></li></ul>')]),
    edit('longEdit/pasteListThenParagraphIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<ul><li><p>x</p></li></ul><p>y</p>')]),
    edit('longEdit/pasteParagraphThenLongItemIntoItem', `${ul(li(p('ab')))}${z}`, [at(0, 1), html('<p>x</p><ul><li><p>y</p><p>z</p></li></ul>')]),
    edit('longEdit/pasteQuoteIntoSecondParagraph', `${ul(li(p('a'), p('bc')))}${z}`, [at(1, 1), html('<p>x</p><blockquote><p>q</p></blockquote><p>y</p>')]),
    edit('longEdit/pasteListThenParagraphIntoSecondParagraph', `${ul(li(p('a'), p('bc')))}${z}`, [at(1, 1), html('<ul><li><p>x</p></li></ul><p>y</p>')]),
  ];
}

/**
 * Editing alignment (171-4): the Align center toggle, TextAlign's shortcuts, and what
 * Return, Backspace, Delete, the block and list commands, the input rules and paste do to
 * a block's alignment, recorded on headless Tiptap.
 */
function alignEdits() {
  const at = (block, offset) => ({ at: [block, offset] });
  const select = (from, to) => ({ select: [from, to] });
  const key = (name) => ({ key: name });
  const keys = (value) => ({ typeKeys: value });
  const command = (name) => ({ command: name });
  const html = (text) => ({ pasteHTML: text });
  const text = (value) => ({ pasteText: value });
  const al = (tag, content = '', value = 'center') => `<${tag} style="text-align: ${value};">${content}</${tag}>`;
  const p = (content = '') => `<p>${content}</p>`;
  const center = command('alignCenter');
  const task = (inner) => `<ul data-type="taskList"><li data-checked="true" data-type="taskItem"><label><input type="checkbox" checked="" disabled=""><span></span></label><div>${inner}</div></li></ul>`;
  return [
    // The Align center button
    edit('alignEdit/centerParagraph', p('ab'), [at(0, 1), center]),
    edit('alignEdit/centerTogglesOff', al('p', 'ab'), [at(0, 1), center]),
    edit('alignEdit/centerOverRight', al('p', 'ab', 'right'), [at(0, 1), center]),
    edit('alignEdit/centerHeading', `<h2>ab</h2>${p()}`, [at(0, 0), center]),
    edit('alignEdit/centerEmptyLastParagraph', `${p('a')}${p()}`, [at(1, 0), center, keys('b')]),
    edit('alignEdit/centerListItem', `<ul><li>${p('a')}</li></ul>${p()}`, [at(0, 0), center]),
    edit('alignEdit/centerTaskItem', `${task(p('a'))}${p()}`, [at(0, 0), center]),
    edit('alignEdit/centerInQuote', `<blockquote>${p('a')}</blockquote>${p()}`, [at(0, 0), center]),
    edit('alignEdit/centerInCodeDoesNothing', `<pre><code>a</code></pre>${p()}`, [at(0, 0), center]),
    edit('alignEdit/centerSelectionMixed', `${p('a')}${al('p', 'b')}<h2>c</h2>`, [select([0, 0], [2, 1]), center]),
    edit('alignEdit/centerSelectionFirstCentred', `${al('p', 'a')}${p('b')}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionBothCentred', `${al('p', 'a')}${al('p', 'b')}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionTwoCentredItems', `<ul><li>${al('p', 'a')}</li><li>${al('p', 'b')}</li></ul>${p()}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionIntoCentredQuote', `${al('p', 'a')}<blockquote>${al('p', 'b')}</blockquote>${p()}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionOverCode', `${al('p', 'abcdef')}<pre><code>x</code></pre>${p()}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionOverRule', `${al('p', 'abcdef')}<hr>${al('p', 'x')}`, [select([0, 0], [1, 1]), center]),
    edit('alignEdit/centerSelectionInsideOneParagraph', al('p', 'abcdef'), [select([0, 1], [0, 3]), center]),
    // TextAlign's shortcuts
    edit('alignEdit/shortcutLeft', p('ab'), [at(0, 1), key('Mod-Shift-l')]),
    edit('alignEdit/shortcutCenter', p('ab'), [at(0, 1), key('Mod-Shift-e')]),
    edit('alignEdit/shortcutCenterOnCentredKeepsIt', al('p', 'ab'), [at(0, 1), key('Mod-Shift-e')]),
    edit('alignEdit/shortcutRight', p('ab'), [at(0, 1), key('Mod-Shift-r')]),
    edit('alignEdit/shortcutJustifyHeading', `<h2>ab</h2>${p()}`, [at(0, 1), key('Mod-Shift-j')]),
    edit('alignEdit/shortcutInCodeDoesNothing', `<pre><code>a</code></pre>${p()}`, [at(0, 0), key('Mod-Shift-r')]),
    edit('alignEdit/shortcutSelectionOverCode', `${p('a')}<pre><code>x</code></pre>${p('b')}`, [select([0, 0], [2, 1]), key('Mod-Shift-r')]),
    // Return and a hard break
    edit('alignEdit/returnMiddle', al('p', 'ab'), [at(0, 1), key('Enter')]),
    edit('alignEdit/returnEnd', al('p', 'ab'), [at(0, 2), key('Enter')]),
    edit('alignEdit/returnStart', al('p', 'ab'), [at(0, 0), key('Enter')]),
    edit('alignEdit/returnEndOfHeading', `${al('h2', 'ab', 'right')}${p()}`, [at(0, 2), key('Enter')]),
    edit('alignEdit/returnMiddleOfHeading', `${al('h2', 'ab', 'right')}${p()}`, [at(0, 1), key('Enter')]),
    edit('alignEdit/returnInItem', `<ul><li>${al('p', 'ab')}</li></ul>${p()}`, [at(0, 1), key('Enter')]),
    edit('alignEdit/returnInTaskItem', `${task(al('p', 'ab'))}${p()}`, [at(0, 1), key('Enter')]),
    edit('alignEdit/returnInEmptyItem', `<ul><li>${p('a')}</li><li>${al('p')}</li></ul>${p()}`, [at(1, 0), key('Enter')]),
    edit('alignEdit/returnInEmptyQuotedParagraph', `<blockquote>${p('a')}${al('p')}</blockquote>${p()}`, [at(1, 0), key('Enter')]),
    edit('alignEdit/hardBreak', al('p', 'ab'), [at(0, 1), key('Shift-Enter')]),
    // Backspace, Delete and a selection
    edit('alignEdit/backspaceJoinsIntoCentred', `${al('p', 'a')}${al('p', 'b', 'right')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/backspaceJoinsIntoPlain', `${p('a')}${al('p', 'b', 'right')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/backspaceAfterEmptyParagraph', `${p()}${al('p', 'b', 'right')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/backspaceIntoEmptyCentred', `${al('p')}${p('b')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/deleteJoins', `${al('p', 'a')}${al('p', 'b', 'right')}`, [at(0, 1), key('Delete')]),
    edit('alignEdit/backspaceLiftsItem', `<ul><li>${al('p', 'a')}</li></ul>${p()}`, [at(0, 0), key('Backspace')]),
    edit('alignEdit/backspaceAfterItem', `<ul><li>${p('a')}</li></ul>${al('p', 'b')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/deleteBeforeCentredParagraph', `<ul><li>${p('a')}</li></ul>${al('p', 'b')}`, [at(0, 1), key('Delete')]),
    edit('alignEdit/backspaceAfterQuote', `<blockquote>${p('a')}</blockquote>${al('p', 'b')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/backspaceCodeAfterCentred', `${al('p', 'a')}<pre><code>b</code></pre>${p()}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/backspaceCentredAfterCode', `<pre><code>a</code></pre>${al('p', 'b')}`, [at(1, 0), key('Backspace')]),
    edit('alignEdit/selectionAcross', `${al('p', 'ab')}${al('p', 'cd', 'right')}`, [select([0, 1], [1, 1]), key('Backspace')]),
    edit('alignEdit/selectionOfEverything', `${al('p', 'ab')}${p('cd')}`, [select([0, 0], [1, 2]), key('Backspace')]),
    edit('alignEdit/typeOverEverything', `${al('p', 'ab')}${p('cd')}`, [select([0, 0], [1, 2]), keys('x')]),
    edit('alignEdit/selectionFromStartOfBlock', `${al('p', 'ab')}${al('p', 'cd', 'right')}${p('e')}`, [select([0, 0], [1, 1]), key('Backspace')]),
    // Block and list commands
    edit('alignEdit/headingKeepsIt', al('p', 'a'), [at(0, 0), command('heading2')]),
    edit('alignEdit/paragraphFromHeadingKeepsIt', `${al('h2', 'a')}${p()}`, [at(0, 0), command('paragraph')]),
    edit('alignEdit/headingInsideOneParagraphKeepsIt', al('p', 'abc'), [select([0, 0], [0, 2]), command('heading2')]),
    edit('alignEdit/headingOverTwoBlocksDropsIt', `${al('h1', 'a')}${p('b')}`, [select([0, 0], [1, 1]), command('heading1')]),
    edit('alignEdit/paragraphOverTwoBlocksDropsIt', `${al('h2', 'a')}${al('h2', 'b')}${p()}`, [select([0, 0], [1, 1]), command('paragraph')]),
    edit('alignEdit/bulletListKeepsIt', al('p', 'a'), [at(0, 0), command('bulletList')]),
    edit('alignEdit/bulletListOffKeepsIt', `<ul><li>${al('p', 'a')}</li></ul>${p()}`, [at(0, 0), command('bulletList')]),
    edit('alignEdit/checklistKeepsIt', al('p', 'a'), [at(0, 0), command('taskList')]),
    edit('alignEdit/tabKeepsIt', `<ul><li>${p('a')}</li><li>${al('p', 'b')}</li></ul>${p()}`, [at(1, 0), key('Tab')]),
    edit('alignEdit/quoteKeepsIt', al('p', 'a'), [at(0, 0), command('blockquote')]),
    edit('alignEdit/quoteOffKeepsIt', `<blockquote>${al('p', 'a')}</blockquote>${p()}`, [at(0, 0), command('blockquote')]),
    edit('alignEdit/codeBlockDropsIt', al('p', 'a'), [at(0, 0), command('codeBlock')]),
    edit('alignEdit/ruleSplitsCentred', al('p', 'ab'), [at(0, 1), command('horizontalRule')]),
    edit('alignEdit/ruleAtEndOfCentred', al('p', 'ab'), [at(0, 2), command('horizontalRule')]),
    edit('alignEdit/exitCodeAfterCentred', `${al('p', 'x')}<pre><code>a</code></pre>${p()}`, [at(1, 1), key('Shift-Enter')]),
    // Input rules
    edit('alignEdit/quoteRuleKeepsIt', al('p'), [at(0, 0), keys('> a')]),
    edit('alignEdit/codeRuleDropsIt', al('p'), [at(0, 0), keys('``` a')]),
    edit('alignEdit/ruleRuleKeepsItBelow', al('p'), [at(0, 0), keys('---')]),
    // Paste
    edit('alignEdit/pasteTextLinesIntoCentred', al('p', 'ab'), [at(0, 1), text('x\ny')]),
    edit('alignEdit/pasteTextLineIntoCentred', al('p', 'ab'), [at(0, 1), text('x')]),
    edit('alignEdit/pasteTextAtStartOfCentred', al('p', 'ab'), [at(0, 0), text('x\ny')]),
    edit('alignEdit/pasteParagraphsIntoEmptyCentred', `${p('a')}${al('p')}`, [at(1, 0), html('<p>x</p><p>y</p>')]),
    edit('alignEdit/pasteCentredParagraphJoins', p('ab'), [at(0, 1), html(al('p', 'x'))]),
    edit('alignEdit/pasteCentredHeadingAtStart', p('ab'), [at(0, 0), html(`${al('h2', 'x')}<p>y</p>`)]),
    edit('alignEdit/pasteCentredHeadingInMiddle', p('ab'), [at(0, 1), html(`${al('h2', 'x')}<p>y</p>`)]),
    edit('alignEdit/pasteAlignedLastBlock', p('ab'), [at(0, 1), html(`<p>x</p>${al('p', 'y', 'right')}`)]),
    edit('alignEdit/pasteAlignedMiddleBlock', p('ab'), [at(0, 1), html(`<p>x</p>${al('p', 'y', 'right')}<p>z</p>`)]),
    edit('alignEdit/pasteIntoCentredHeading', `${al('h2', 'ab')}${p()}`, [at(0, 1), html(`${al('p', 'x', 'right')}<p>y</p>`)]),
    edit('alignEdit/pasteAlignedIntoEmptyNote', p(), [at(0, 0), html(`${al('h2', 'x')}${al('p', 'y', 'right')}`)]),
    edit('alignEdit/pasteAlignedListItem', p('ab'), [at(0, 1), html(`<p>x</p><ul><li>${al('p', 'y', 'right')}</li></ul>`)]),
    edit('alignEdit/pasteAlignedInQuote', p('ab'), [at(0, 1), html(`<p>x</p><blockquote>${al('p', 'y', 'right')}</blockquote><p>z</p>`)]),
    edit('alignEdit/pasteMarkdownIntoCentred', al('p', 'ab'), [at(0, 1), text('**x**\n\ny')]),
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
    ...nestedLists(),
    ...listEdits(),
    ...nestedListEdits(),
    ...checklists(),
    ...checklistKeyEdits(),
    ...checklistCommandEdits(), ...nestedSelectionEdits(),
    ...pasteEdits(),
    ...typingEdits(),
    ...markEdits(),
    ...links(),
    ...linkEdits(),
    ...blocks(),
    ...blockEdits(),
    ...alignment(),
    ...alignEdits(),
    ...longItems(),
    ...longItemEdits(),
    ...longItemReviewEdits(),
  ];
}

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

/** Puts a jsdom window's globals on globalThis, as Vitest's jsdom environment does. */
async function installDom() {
  const { JSDOM } = await import('jsdom');
  // `pretendToBeVisual` gives requestAnimationFrame, which Tiptap's focus() uses.
  const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost/', pretendToBeVisual: true });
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
  const { Editor } = await server.ssrLoadModule('@tiptap/core');
  return { pipeline, Editor, close: () => server.close() };
}

function toAsciiJson(value) {
  const json = JSON.stringify(value, null, 2);
  return `${json.replace(/[\u007f-￿]/g, (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)}\n`;
}

const utf8Hex = (text) => Buffer.from(text, 'utf8').toString('hex');

export async function buildCorpus(root = process.cwd()) {
  const closeDom = await installDom();
  const { pipeline, Editor, close } = await loadPipeline(root);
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
      } else if (entry.source === 'edit') {
        // The input must already be what the web stores, so iOS opens the same note.
        assert.equal(pipeline.editorStoredForms(entry.input).stored, entry.input, `${entry.name}: the input is not a stored form`);
        record.stored = entry.input;
        record.steps = entry.steps;
        let after;
        try {
          after = pipeline.editorStoredFormAfter(entry.input, entry.steps);
        } catch (error) {
          throw new Error(`${entry.name}: ${error.message}`, { cause: error });
        }
        record.storedAfterEdit = after.stored;
        record.caretAfterEdit = after.caret;
        if (entry.ios) {
          assert.notEqual(entry.ios.stored, after.stored, `${entry.name}: iOS is said to differ, but the web stores the same`);
          record.ios = entry.ios;
        }
      } else if (entry.source === 'checklistEdit') {
        assert.equal(pipeline.editorStoredForms(entry.input).stored, entry.input, `${entry.name}: the input is not a stored form`);
        assert.ok(entry.steps.some((step) => 'check' in step || step.command === 'taskList'), `${entry.name}: the pipeline can run every step, so make it an edit case`);
        record.stored = entry.input;
        record.steps = entry.steps;
        const after = runChecklistEdit(pipeline, Editor, entry.input, entry.steps);
        record.storedAfterEdit = after.stored;
        record.caretAfterEdit = after.caret;
        if (entry.ios) {
          assert.notEqual(entry.ios.stored, after.stored, `${entry.name}: iOS is said to differ, but the web stores the same`);
          record.ios = entry.ios;
        }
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
    const linkAddresses = linkAddressInputs().map((input) => ({ input, address: pipeline.parseLinkAddress(input) }));
    return {
      about: [
        'The note HTML corpus, written by the web code. Do not edit: run node scripts/note-html-corpus.mjs.',
        'Every case is synthetic. No real note content.',
      ],
      schemaMarkOrder: SCHEMA_MARK_ORDER,
      cases: out,
      linkAddresses,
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
      // Name the first lines that differ, so a stale file on CI says why without a rerun.
      const was = committed.split('\n');
      const now = fresh.split('\n');
      let shown = 0;
      for (let line = 0; line < Math.max(was.length, now.length) && shown < 8; line += 1) {
        if (was[line] === now[line]) continue;
        console.error(`line ${line + 1}\n  committed: ${was[line]}\n  generated: ${now[line]}`);
        shown += 1;
      }
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
