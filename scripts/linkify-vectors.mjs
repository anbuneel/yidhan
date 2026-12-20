// What linkifyjs finds, for the iOS autolinker to match.
//
//   node scripts/linkify-vectors.mjs           writes the file
//   node scripts/linkify-vectors.mjs --check   fails if the committed file is stale
//
// The web editor's Link extension (@tiptap/extension-link) calls linkifyjs two ways:
// `tokenize(word).map((t) => t.toObject('http'))` when a word is typed, and
// `find(text, { defaultProtocol: 'http' })` on a paste of plain text. The web registers
// no custom protocols, so neither does this script. Linkify.swift is a port of the
// scanner and parser; LinkifyTests.swift replays every vector here.
//
// `tlds` and `utlds` are the decoded top-level domain lists, so the test can check the
// Swift copy of the encoded lists as a whole.
//
// Every input is synthetic. Never put real note content here.

import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { find, tokenize } from 'linkifyjs';

const OUTPUT_PATH = 'ios/YidhanCore/Tests/Fixtures/linkify-vectors.json';
const LINKIFY_PATH = 'node_modules/linkifyjs/dist/linkify.mjs';

const HAND = [
  // Nothing to link.
  '',
  ' ',
  '   \t  ',
  '\n',
  '\r\n',
  '\n\n\n',
  'hello',
  'hello world',
  'Hello, World!',
  '12345',
  '3.14',
  'a.b',
  'notes and more notes',
  'foo.notatld',
  'example.com1',
  'example.c',
  'example.',
  '.com',
  'com',
  '...',
  '@',
  '@example.com',
  'user@',
  'http://',
  'http:',
  'https:/',
  'mailto:',
  'file:',
  '://example.com',
  'Ünïcödé wörds',
  '日本語のテキスト',
  // Bare domains.
  'example.com',
  'EXAMPLE.COM',
  'Example.Com',
  'www.example.com',
  'WWW.Example.org',
  'sub.domain.example.co.uk',
  'my-site.io',
  'my--site.dev',
  '-example.com',
  'example-.com',
  'a.co',
  'x.ai',
  'example.museum',
  'example.photography',
  'example.xn--p1ai',
  'example.com.',
  'example.com..',
  'go to example.com now',
  'go to example.com.',
  'go to example.com, then',
  'example.com!',
  'example.com?',
  'example.com;',
  'example.com:',
  'example.com:8080',
  'example.com:8080/',
  'example.com:8080/path?x=1#y',
  'example.com:abc',
  'example.com:',
  // Paths, queries and fragments.
  'example.com/',
  'example.com/path',
  'example.com/path.',
  'example.com/path/',
  'example.com/path/to/page.html',
  'example.com/path?query=1&b=2',
  'example.com/path?query=1&b=2.',
  'example.com?q=1',
  'example.com?',
  'example.com#frag',
  'example.com/#/route',
  'example.com/a_b-c~d%20e',
  'example.com/a+b=c$d*e',
  "example.com/it's",
  'example.com/"quoted"',
  'example.com/path,with,commas',
  'example.com/path;semi',
  'example.com/path:colon',
  'example.com/path!',
  'example.com/@user',
  'example.com/a|b^c`d',
  'example.com/back\\slash',
  'example.com/%',
  'example.com/a%',
  'example.com/<tag>',
  'example.com/{brace}',
  // Schemes.
  'http://example.com',
  'https://example.com',
  'HTTPS://EXAMPLE.COM/PATH',
  'Http://Example.com',
  'ftp://files.example.com/pub',
  'ftps://files.example.com',
  'file:///home/user/notes.txt',
  'file://localhost/etc',
  'mailto:user@example.com',
  'MAILTO:User@Example.com',
  'mailto:user@example.com?subject=hi',
  'tel:+15551234567',
  'sms:12345',
  'javascript:alert(1)',
  'JavaScript:void(0)',
  'data:text/plain,hi',
  'custom://thing',
  'git+ssh://host/repo',
  'ssh://host',
  'http://localhost',
  'http://localhost:3000/api',
  'https://user:pass@example.com/',
  'https://example.com:443',
  'http://127.0.0.1',
  'http://127.0.0.1:8080/x',
  'http://[::1]:3000',
  'http://example',
  'https://foo',
  'http:example.com',
  'http:/example.com',
  'http:///example.com',
  'https://example.com/path?query#hash',
  'https://example.com/a(b)c',
  'https://en.wikipedia.org/wiki/Foo_(bar)',
  'https://en.wikipedia.org/wiki/Foo_(bar))',
  '(https://en.wikipedia.org/wiki/Foo_(bar))',
  'https://example.com/a[b]c',
  'https://example.com/a{b}c',
  'https://example.com/a<b>c',
  'https://example.com/（全角）',
  'https://example.com/「x」',
  'https://example.com/『x』',
  'https://example.com/＜x＞',
  'https://example.com/path(',
  'https://example.com/path(.',
  'https://example.com/path(x',
  'https://example.com/path(x.',
  'https://example.com/((x))',
  'https://example.com/)',
  'http://example.com/?',
  'http://example.com/?a',
  'http://example.com/,',
  "http://example.com/'",
  'http://example.com/"',
  'http://example.com/:',
  'http://example.com/!',
  'http://example.com/.',
  'http://example.com/..',
  // Localhost and numbers.
  'localhost',
  'localhost:3000',
  'localhost:3000/path',
  'LOCALHOST',
  'localhost.',
  'localhostx',
  'mylocalhost',
  '127.0.0.1',
  '127.0.0.1:8080',
  '192.168.1.1/admin',
  '1.2.3',
  '1.2.3.4.5',
  '999.999.999.999',
  '0.0.0.0',
  '1.com',
  '123.com',
  '1example.com',
  'example1.com',
  'ex4mple.co',
  // Emails.
  'user@example.com',
  'User@Example.COM',
  'first.last@example.com',
  'user+tag@example.com',
  'user_name@example.co.uk',
  'user-name@sub.example.org',
  "o'brien@example.ie",
  'user@localhost',
  'user@example',
  'user@example.notatld',
  'user@@example.com',
  'user.@example.com',
  '.user@example.com',
  'user..name@example.com',
  'user@example.com.',
  'Email me at user@example.com, thanks!',
  '<user@example.com>',
  '(user@example.com)',
  'http@example.com',
  'mailto@example.com',
  'user@-example.com',
  'user@example-.com',
  'user@exa--mple.com',
  '~user@example.com',
  'user%x@example.com',
  'a{b}@example.com',
  'user@example.com/path',
  'user@example.com:25',
  'user@bücher.de',
  // Trailing punctuation and quotes.
  'example.com.',
  'example.com,',
  'example.com)',
  'example.com]',
  'example.com}',
  'example.com>',
  'example.com"',
  "example.com'",
  '"example.com"',
  "'example.com'",
  '“example.com”',
  '‘example.com’',
  '«example.com»',
  'see https://example.com/page.',
  'see https://example.com/page...',
  'see https://example.com/page?!',
  'see https://example.com/page);',
  // Brackets.
  '(example.com)',
  '[example.com]',
  '{example.com}',
  '<example.com>',
  '（example.com）',
  '「example.com」',
  '『example.com』',
  '＜example.com＞',
  '(https://example.com)',
  '[https://example.com]',
  '<https://example.com>',
  '(see example.com/path)',
  '(example.com/path)',
  '(example.com/path(1))',
  '[link](https://example.com)',
  '[example.com](https://example.com)',
  '![image](https://example.com/a.png)',
  '<a href="https://example.com">x</a>',
  // Unicode domains and text.
  'bücher.de',
  'BÜCHER.de',
  'https://bücher.de/straße',
  'münchen.de/stadt',
  'пример.рф',
  'пример.испытание',
  'example.рф',
  'пример.com',
  '例子.中国',
  '例子.公司',
  'example.中国',
  'http://例子.测试',
  'παράδειγμα.ελ',
  'مثال.إختبار',
  'mañana.es',
  'ÀÉÎ.fr',
  'a1ü.de',
  'ü1.de',
  '1ü.de',
  'üa.de',
  // Emoji.
  '😀',
  '😀😀',
  '👨‍👩‍👧',
  '❤️',
  '❤️.com',
  '😀.com',
  'i❤️.ws',
  'http://😀.ws',
  '😀example.com',
  'example.com😀',
  'example.com/😀',
  'https://example.com/😀',
  '😀 example.com 😀',
  '#hashtag',
  '😀#',
  '😀1',
  '1😀',
  '©',
  '™ example.com',
  '\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}',
  '\u{FE0F}',
  '\u{200D}',
  // CJK and full-width text around a URL.
  '请访问example.com获取更多',
  '请访问 example.com 获取更多',
  '見てhttps://example.com/パス。',
  'リンク：https://example.com、です',
  'サイト「example.com」',
  'サイト（example.com）です',
  'テスト・example.com・テスト',
  '한국어 example.com 텍스트',
  'example.com。',
  'example.com，',
  // Whitespace.
  'example.com\nexample.org',
  'example.com\r\nexample.org',
  'example.com\texample.org',
  'a\u00a0example.com',
  'a\u2003example.com',
  'a\u3000example.com',
  'example.com\u200bfoo',
  'example.com\ufffcfoo',
  '\ufffc',
  ' \n ',
  '\t\n\t',
  '\r',
  '\r\r\n',
  '\u2028example.com',
  // Several links, and links touching.
  'example.com example.org',
  'example.com,example.org',
  'example.com/example.org',
  'example.com.example.org',
  'example.comexample.org',
  'https://a.comhttps://b.com',
  'user@example.comhttps://example.org',
  'one.com two.org three.net user@four.io',
  'http://a.com http://b.com http://c.com',
  'Visit example.com or email me@example.com.',
  'Links: https://a.com/x, https://b.org/y; done.',
  // Odd joins.
  'a.b.c.d.e.f.g.h.i.j',
  'a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a',
  'example.com/a/b/c/d/e/f/g/h',
  '-.-.-.com',
  '___.com',
  'a_b.com',
  'a&b.com',
  'a@b@c.com',
  'a@b.c@d.com',
  'mailto:a@b.com,c@d.com',
  'http://example.com/path?a=1&b=2#frag:with:colons',
  'www.',
  'www',
  'http',
  'https',
  'mailto',
  'file',
  'ftp.example.com',
  'mailto.example.com',
  'http.example.com',
  'https-thing.com',
  'file-host.org',
  'localhost-x.com',
  'example.com:80:90',
  'example.com:/path',
  'example.com::',
  'example.co.',
  'example.co.u',
  'example.co.uk.',
  'x'.repeat(70) + '.com',
  'https://example.com/' + 'a'.repeat(100),
];

// A fixed-seed PRNG (mulberry32), so the generated set never changes on its own.
function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const FRAGMENTS = [
  'example', 'com', 'org', 'io', 'notatld', 'co', 'uk', 'de', 'рф', '中国', 'www', 'localhost',
  'http', 'https', 'ftp', 'mailto', 'file', 'tel', 'user', 'a', 'Z', 'ü', 'bücher', '例子',
  '😀', '❤️', '\u200d', '\ufe0f', '1', '42', '127', '0', '.', '.', '.', '/', '/', ':', ':',
  '//', '@', '-', '_', '~', '+', '=', '&', '?', '#', '%', '!', ',', ';', "'", '"', '`',
  '*', '$', '^', '|', '\\', '(', ')', '[', ']', '{', '}', '<', '>', '（', '）', '「', '」',
  '『', '』', '＜', '＞', '・', '。', ' ', ' ', '\n', '\t', '\r', '\u00a0', '\ufffc',
];

const PREFIXES = ['', '', '', ' ', 'see ', '(', '[', '<', '"', '“', '（', '「', '請', 'x', '😀', '\n', 'a@', '.'];
const SCHEMES = ['', '', '', 'http://', 'https://', 'HTTPS://', 'ftp://', 'mailto:', 'file:', 'tel:', 'http:/', 'foo://'];
const LABELS = ['example', 'Ex-ample', 'a', 'www', 'sub', 'bücher', 'пример', '例子', '😀', 'x1', '42', 'localhost', 'user.name'];
const TLDS = ['com', 'org', 'io', 'CO', 'uk', 'рф', '中国', 'notatld', 'c', '1', 'museum'];
const TAILS = ['', '', '', ':8080', '/', '/path', '/a.b', '/a(b)', '/a(b', '?q=1', '#x', '/%20', "/it's", '/😀', '/「x」', '@example.com'];
const ENDS = ['', '', '', '.', ',', '!', '?', ')', ']', '>', '"', '”', '）', '」', '。', '...', ':', ';', ' ok', '\n'];

function generated(count) {
  const next = mulberry32(0x5eed171);
  const pick = (list) => list[Math.floor(next() * list.length)];
  const out = [];
  for (let i = 0; i < count; i++) {
    let text = '';
    if (i % 2 === 0) {
      // Loose fragments, for joins no one would write by hand.
      const parts = 2 + Math.floor(next() * 9);
      for (let p = 0; p < parts; p++) text += pick(FRAGMENTS);
    } else {
      // Something shaped like a link, with odd edges.
      const labels = 1 + Math.floor(next() * 3);
      const host = Array.from({ length: labels }, () => pick(LABELS)).join('.');
      text = pick(PREFIXES) + pick(SCHEMES) + host + '.' + pick(TLDS) + pick(TAILS) + pick(ENDS);
    }
    out.push(text);
  }
  return out;
}

function decodedTlds() {
  // The same decoding linkify runs at startup, on the same two strings.
  const source = readFileSync(resolve(process.cwd(), LINKIFY_PATH), 'utf8');
  const read = (name) => {
    const match = source.match(new RegExp(`const ${name} = '([^']*)';`));
    if (!match) throw new Error(`${name} not found in ${LINKIFY_PATH}`);
    return match[1];
  };
  const decode = (encoded) => {
    const words = [];
    const stack = [];
    let i = 0;
    while (i < encoded.length) {
      let digits = 0;
      while (/[0-9]/.test(encoded[i + digits] ?? '')) digits++;
      if (digits > 0) {
        words.push(stack.join(''));
        for (let n = parseInt(encoded.substring(i, i + digits), 10); n > 0; n--) stack.pop();
        i += digits;
      } else {
        stack.push(encoded[i]);
        i++;
      }
    }
    return words;
  };
  return { tlds: decode(read('encodedTlds')), utlds: decode(read('encodedUtlds')) };
}

function buildVectors() {
  const version = JSON.parse(readFileSync(resolve(process.cwd(), 'node_modules/linkifyjs/package.json'), 'utf8')).version;
  const inputs = [];
  const seen = new Set();
  for (const text of [...HAND, ...generated(300)]) {
    if (seen.has(text)) continue;
    seen.add(text);
    inputs.push(text);
  }
  const tokenizeVectors = inputs.map((input) => ({
    input,
    tokens: tokenize(input).map((token) => {
      const { type, value, href, isLink, start, end } = token.toObject('http');
      return { type, value, href, isLink, start, end };
    }),
  }));
  const findVectors = inputs.map((input) => ({
    input,
    links: find(input, { defaultProtocol: 'http' }).map(({ type, value, href, isLink, start, end }) => ({
      type,
      value,
      href,
      isLink,
      start,
      end,
    })),
  }));
  return { linkify: version, ...decodedTlds(), tokenize: tokenizeVectors, find: findVectors };
}

// Escapes every character past ASCII, so the file is ASCII.
function toAsciiJson(value) {
  const json = JSON.stringify(value, null, 1);
  return `${json.replace(/[\u007f-\uffff]/g, (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)}\n`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const outputFile = resolve(process.cwd(), OUTPUT_PATH);
  const fresh = toAsciiJson(buildVectors());
  if (process.argv.includes('--check')) {
    let committed = '';
    try {
      committed = readFileSync(outputFile, 'utf8');
    } catch {
      // Missing counts as stale.
    }
    if (committed !== fresh) {
      console.error(`${OUTPUT_PATH} is stale. Run: node scripts/linkify-vectors.mjs`);
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
