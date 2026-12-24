// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// A little of everything that V8's C++ does (its runtime, its parsers and
// compilers, ICU, Temporal's Rust, WebAssembly, threads), each with a known
// answer: whether a build of it, not only its generated code, is right. For d8,
// with the flags tools/test-v8.sh gives it.
'use strict';

let failed = 0;
const same = (what, got, expected) => {
  const a = JSON.stringify(got, (k, v) => typeof v === 'bigint' ? v + 'n' : v), b = JSON.stringify(expected);
  if (a !== b) { ++failed; print('FAILED ' + what + ': ' + a + ', not ' + b); }
};
const throws = (what, kind, f) => {
  try { f(); } catch (e) { if (e instanceof kind) return e; print('FAILED ' + what + ': ' + e); ++failed; return e; }
  ++failed; print('FAILED ' + what + ': nothing thrown');
};
const hot = (f, n = 3000) => { let r; for (let i = 0; i < n; ++i) r = f(i); return r; };

// Numbers: printing, parsing, integers' limits, what the FPU rounds.
same('numbers', [0.1 + 0.2, 1e21, 1 / 3, -1e-7, 123456789012345680000, 5e-324, 1.7976931348623157e308, (25).toString(36),
  (0.000001234).toExponential(2), (1234.5678).toFixed(2), (255.5).toString(16), parseFloat('3.14abc'), parseInt('0x1f'), +'  42  ', +'1e1000' === Infinity,
  (-7) % 3, -7 >> 1, -7 >>> 28, 2 ** 31 | 0, Math.imul(0x7fffffff, 3), Math.clz32(1), Math.fround(0.1), Math.hypot(3, 4), Math.round(-0.5) === 0],
  [0.30000000000000004, 1e21, 0.3333333333333333, -1e-7, 123456789012345680000, 5e-324, 1.7976931348623157e308, 'p', '1.23e-6', '1234.57', 'ff.8', 3.14, 31, 42, true,
  -1, -4, 15, -2147483648, 2147483645, 31, 0.10000000149011612, 5, true]);
same('math', [Math.sin(1), Math.exp(1), Math.log(10), Math.pow(2, 0.5), Math.atan2(1, 2), Math.cbrt(27), Math.tanh(0.5), Math.log2(8), Math.expm1(1e-10)].map(x => x.toFixed(12)),
  ['0.841470984808', '2.718281828459', '2.302585092994', '1.414213562373', '0.463647609001', '3.000000000000', '0.462117157260', '3.000000000000', '0.000000000100']);
same('integers', hot(i => { let x = 0; for (let k = 0; k < 40; ++k) x = (x * 31 + (k ^ i % 7)) | 0; return x; }), (() => { let x = 0; for (let k = 0; k < 40; ++k) x = Number(BigInt.asIntN(32, BigInt(x) * 31n + BigInt(k ^ 2999 % 7))); return x; })());
same('division', hot(i => [(i + 1000) / 7 | 0, (i + 1000) % 7, -(i + 1000) / 8 | 0, (4294967295 - i) >>> 0 % 10, ((4294967295 - i) / 3) >>> 0]), [571, 2, -499, 4294964296, 1431654765]);
same('bigint', [2n ** 200n, (-(2n ** 70n)) / 3n, 2n ** 70n % 1000007n, BigInt.asUintN(64, -1n), BigInt('0x' + 'f'.repeat(40)), (3n ** 400n).toString().length, (7n ** 300n / 7n ** 299n)],
  ['1606938044258990275541962092341162602522202993782792835301376n', '-393530540239137101141n', String(1180591620717411303424n % 1000007n) + 'n', '18446744073709551615n', '1461501637330902918203684832716283019655932542975n', 191, '7n']);

// Strings and regular expressions, in bytes and in 16 bits, and from the end.
same('strings', ['ёжик'.toUpperCase(), 'İ'.toLowerCase().length, 'straße'.toUpperCase(), 'a-b-c'.replaceAll('-', '+'), '𝒳y'.codePointAt(0), [...'👨‍👩‍👧é'].length, 'e\u0301'.normalize('NFC').length,
  'abc'.padStart(6, '12'), ' x '.trim(), 'x'.repeat(5), 'a,b,,c'.split(','), 'ünïcödé'.localeCompare('unicode'), encodeURIComponent('ж/ы?'), decodeURI('%D0%B6'), escape('ж'), 'a\ud800b'.isWellFormed()],
  ['ЁЖИК', 2, 'STRASSE', 'a+b+c', 119987, 6, 1, '121abc', 'x', 'xxxxx', ['a', 'b', '', 'c'], 1, '%D0%B6%2F%D1%8B%3F', 'ж', '%u0436', false]);
same('regexp', ['2026-12-23'.replace(/(?<y>\d+)-(?<m>\d+)-(?<d>\d+)/, '$<d>.$<m>.$<y>'), 'aBc'.match(/b/i).index, 'x1y22z333'.match(/\d+/g), /(?<=\$)\d+(?!\d|\.)/.exec('a$12.5 $345')[0], 'Привет, мир'.match(/\p{L}+/gu),
  'a\nb'.match(/^b$/m)[0], /(a+)+b/.test('a'.repeat(20) + 'b'), 'aaa'.lastIndexOf('a'), /^(?:(\d+)|(\w+))$/.exec('abc'), hot(i => /(\w)(\d+)-\1/.exec('zz q' + i + '-q')[2]), 'ſK'.match(/[sk]+/iu)[0].length, [...'a1b2'.matchAll(/[a-z](\d)/g)].map(m => m[1])],
  ['23.12.2026', 1, ['1', '22', '333'], '345', ['Привет', 'мир'], 'b', true, 2, ['abc', null, 'abc'], '2999', 2, ['1', '2']]);

// Objects, arrays, collections, what closures and generators keep.
same('sorting', [[5, 1, 10, 2].sort(), [5, 1, 10, 2].sort((a, b) => a - b), Array.from({ length: 200 }, (_, i) => ({ k: i % 7, i })).sort((a, b) => a.k - b.k).filter(x => x.k === 3).every((x, i, a) => !i || a[i - 1].i < x.i),
  [3, 1, 2].toSorted(), [1, 2, 3, 4].findLast(x => x % 2), [1, [2, [3, [4]]]].flat(Infinity), Object.groupBy([1, 2, 3], x => x % 2 ? 'odd' : 'even')], [[1, 10, 2, 5], [1, 2, 5, 10], true, [1, 2, 3], 3, [1, 2, 3, 4], { odd: [1, 3], even: [2] }]);
same('objects', (() => { const o = {}; for (let i = 0; i < 2000; ++i) o['k' + i] = i; for (let i = 0; i < 2000; i += 2) delete o['k' + i]; const p = new Proxy({}, { get: (t, k) => 'got ' + String(k) });
  class A { #x = 1; static s = 5; get x() { return this.#x; } set x(v) { this.#x = v * 2; } } class B extends A { constructor() { super(); this.x = 21; } }
  return [Object.keys(o).length, o.k1999, p.foo, new B().x, B.s, Reflect.ownKeys({ b: 1, 2: 1, a: 1, 1: 1 }), Object.fromEntries(new Map([['a', 1]])), structuredCloneIsh({ d: [1, { e: 2 }] })]; })(),
  [1000, 1999, 'got foo', 42, 5, ['1', '2', 'b', 'a'], { a: 1 }, { d: [1, { e: 2 }] }]);
function structuredCloneIsh(o) { return d8.serializer.deserialize(d8.serializer.serialize(o)); }
same('collections', (() => { const m = new Map, s = new Set, w = new WeakMap; for (let i = 0; i < 5000; ++i) { m.set(i % 700 + (i & 1 ? 'x' : ''), i); s.add(i * 0.5 % 333); const k = {}; w.set(k, i); if (w.get(k) !== i) return 'weak map'; }
  return [m.size, m.get('699x'), s.size, new Set([1, 2, 3]).union(new Set([3, 4])).size]; })(), [700, 4899, 666, 4]);
same('generators', [[...(function* () { try { yield 1; yield* [2, 3]; } finally { yield 4; } })()], (() => { const { a, ...rest } = { a: 1, b: 2, c: 3 }; const [x, , y = 9, ...z] = [1, 2, undefined, 4, 5]; return [a, rest, x, y, z]; })(), ((a, b = a + 1, ...c) => [a, b, c])(1, undefined, 3), `${1 + 1}${[1, 2]}`],
  [[1, 2, 3, 4], [1, { b: 2, c: 3 }, 1, 9, [4, 5]], [1, 2, [3]], '21,2']);
same('typed arrays', (() => { const b = new ArrayBuffer(64), d = new DataView(b), f = new Float64Array(b), u = new Uint8ClampedArray(4); d.setFloat64(8, Math.PI, true); d.setInt16(0, -2, false); d.setBigUint64(16, 1n << 63n, true); u.set([300, -5, 1.5, 2.5]);
  return [f[1], d.getUint16(0), [...new Uint8Array(b, 16, 8)], [...u], new Int32Array([5, 3, 1]).sort().join(), hot(i => { const a = new Float32Array(16); for (let k = 0; k < 16; ++k) a[k] = k * i; return a.reduce((x, y) => x + y); }), [...new Uint8Array(100).fill(7).subarray(97)]]; })(),
  [Math.PI, 65534, [0, 0, 0, 0, 0, 0, 0, 128], [255, 0, 2, 2], '1,3,5', 359880, [7, 7, 7]]);
same('json', [JSON.stringify({ a: [1, { b: undefined, c: null }], d: new Date(0), e: 'q"\u2028\ud800' }), JSON.parse('{"a":[1,2,{"b":"\\u0436"}],"__proto__":1}').a[2].b, JSON.stringify([1, [2]], null, 1), JSON.parse('[1,2]', (k, v) => typeof v === 'number' ? v + 1 : v)],
  ['{"a":[1,{"c":null}],"d":"1970-01-01T00:00:00.000Z","e":"q\\"\u2028\\ud800"}', 'ж', '[\n 1,\n [\n  2\n ]\n]', [2, 3]]);

// Errors: thrown through C++, out of the deepest call, at bad source text.
const depth = () => { let n = 0; const f = () => { ++n; f(); }; throws('stack overflow', RangeError, f); return n; };
same('errors', [depth() > 500, depth() > 500, throws('syntax', SyntaxError, () => new Function('let a; let a;')).message, throws('type', TypeError, () => null.x).message, throws('json', SyntaxError, () => JSON.parse('{"a":}')).message,
  throws('regexp', SyntaxError, () => new RegExp('(')).message, throws('range', RangeError, () => new Array(-1)).message, new Error('a', { cause: 1 }).cause, /at .*features\.js/.test(new Error('x').stack)],
  [true, true, "Identifier 'a' has already been declared", "Cannot read properties of null (reading 'x')", 'Unexpected token \'}\', "{"a":}" is not valid JSON', 'Invalid regular expression: /(/: Unterminated group', 'Invalid array length', 1, true]);

// ICU and Temporal.
const t = Date.UTC(2026, 11, 23, 5, 6, 7);
same('intl', [new Intl.NumberFormat('ru', { style: 'currency', currency: 'RUB' }).format(1234567.891), new Intl.DateTimeFormat('ru', { dateStyle: 'long', timeZone: 'Asia/Yekaterinburg' }).format(t),
  new Intl.DateTimeFormat('en-US', { dateStyle: 'full', timeStyle: 'long', timeZone: 'America/New_York' }).format(t), new Intl.PluralRules('ru').select(23), ['ё', 'я', 'а', 'е'].sort(new Intl.Collator('ru').compare).join(''),
  new Intl.RelativeTimeFormat('ru').format(-3, 'day'), new Intl.ListFormat('en').format(['a', 'b', 'c']), [...new Intl.Segmenter('ru', { granularity: 'word' }).segment('Раз, два')].filter(s => s.isWordLike).length, (1e6).toLocaleString('de'), new Date(t).toISOString()].map(s => typeof s === 'string' ? s.replace(/[\u00a0\u202f]/g, ' ') : s),
  ['1 234 567,89 ₽', '23 декабря 2026 г.', 'Wednesday, December 23, 2026 at 12:06:07 AM EST', 'few', 'аеёя', '3 дня назад', 'a, b, and c', 2, '1.000.000', '2026-12-23T05:06:07.000Z']);
if (typeof Temporal !== 'undefined')
  same('temporal', [Temporal.PlainDate.from('2026-02-28').add({ months: 1, days: 3 }).toString(), Temporal.Instant.from('2026-03-29T00:30:00Z').toZonedDateTimeISO('Europe/Paris').add({ hours: 1 }).toString(), Temporal.PlainDate.from('2026-12-23').until('2027-03-01', { largestUnit: 'month' }).toString()],
    ['2026-03-31', '2026-03-29T03:30:00+02:00[Europe/Paris]', 'P2M6D']);

// WebAssembly: (func (export "f") (param i32) (result i32)) that sums 1..n in a
// loop, and a 64-bit one that multiplies.
if (typeof WebAssembly !== 'undefined') {
  const wasm = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 12, 2, 96, 1, 127, 1, 127, 96, 2, 126, 126, 1, 126, 3, 3, 2, 0, 1, 7, 9, 2, 1, 102, 0, 0, 1, 103, 0, 1, 10, 38, 2,
    25, 1, 1, 127, 3, 64, 32, 0, 32, 1, 106, 33, 1, 32, 0, 65, 1, 107, 34, 0, 13, 0, 11, 32, 1, 11, 10, 0, 32, 0, 32, 1, 126, 66, 1, 124, 11]);
  let instance;
  try { instance = new WebAssembly.Instance(new WebAssembly.Module(wasm)); } catch (e) { ++failed; print('FAILED wasm: ' + e); }
  if (instance) same('wasm', [hot(i => instance.exports.f(100), 2000), String(instance.exports.g(4294967297n, 3n)), instance.exports.f(100000)], [5050, '12884901892', 705082704]);
}

// Threads: workers that count together, a wait that another one ends.
if (typeof Worker !== 'undefined' && typeof SharedArrayBuffer !== 'undefined') {
  const shared = new Int32Array(new SharedArrayBuffer(16));
  const code = 'onmessage = ({ data }) => { const a = data; for (let i = 0; i < 20000; ++i) Atomics.add(a, 0, 1); let o = []; for (let i = 0; i < 20000; ++i) o.push({ i, s: "s" + i }); Atomics.add(a, 1, o.length); Atomics.add(a, 2, 1); Atomics.notify(a, 2); };';
  const workers = [1, 2, 3].map(() => new Worker(code, { type: 'string' }));
  for (const w of workers) w.postMessage(shared);
  for (let n; (n = Atomics.load(shared, 2)) < 3;) if (Atomics.wait(shared, 2, n, 60000) === 'timed-out') { ++failed; print('FAILED workers: timed out'); break; }
  for (const w of workers) w.terminate();
  same('workers', [shared[0], shared[1]], [60000, 60000]);
}

// Promises, in their order; the answer comes last.
const order = [];
(async () => {
  setTimeout(() => order.push('timer'), 0);
  Promise.resolve().then(() => order.push('micro 1')).then(() => order.push('micro 2'));
  order.push('sync');
  try { await Promise.reject(new Error('no')); } catch (e) { order.push(e.message); }
  const all = await Promise.allSettled([1, Promise.reject(2), new Promise(r => setTimeout(() => r(3), 5))]);
  order.push(all.map(x => x.value ?? x.reason).join());
  async function* g() { yield 1; yield Promise.resolve(2); }
  for await (const x of g()) order.push(x);
  same('promises', order, ['sync', 'micro 1', 'no', 'micro 2', 'timer', '1,2,3', 1, 2]);
  print(failed ? failed + ' failed' : 'ok');
})();
