// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Random regular expressions on random texts: says a sum of all answers, which
// has to be the same whatever way V8 runs them (tools/test-v8.sh compares its
// interpreter, its native code, and both without the bytecode's optimizer).
//   d8 regexp-random.js -- [EXPRESSIONS [SEED]]
'use strict';
const wanted = +(arguments[0] || 3000);
let state = +(arguments[1] || 1) >>> 0;
function random(n) {
  state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
  return Math.floor((state / 4294967296) * n);
}
const pick = (list) => list[random(list.length)];

// Few letters, so that texts do match; some that only Unicode or a folding of
// case tells apart, and some of two units.
const LETTERS = ['a', 'b', 'c', 'a', 'b', 'A', 'B', '0', '1', ' ', '_', '-', '\n', '\u00e9', '\u00c9', '\u0434', '\u0414', '\u212a', '\ud83d\ude00'];
const CLASSES = ['\\w', '\\W', '\\d', '\\D', '\\s', '\\S', '.', '[abc]', '[^abc]', '[a-z]', '[^a-z]', '[A-Z0-9_]', '[^\\s]', '[\\w-]', '[0-9a-f]', '[\\u0400-\\u04ff]', '[ab\\u0434]', '[^\\n]', '[]', '[^]'];
// (What may be matched in many ways is not repeated without an end, nor much in a
// row: such expressions take for ever on some texts.)
let groups, loops, inside;
function escaped(c) { return c === '\n' ? '\\n' : c; }
const letters = (least, more) => Array.from({ length: least + random(more) }, () => escaped(pick(LETTERS))).join('');
function atom(depth) {
  switch (random(depth > 0 ? 14 : 6)) {
    case 0: case 1: case 2: return escaped(pick(LETTERS));
    case 3: return letters(2, 6);
    case 4: case 5: return pick(CLASSES);
    case 6: case 7: groups++; return '(' + disjunction(depth - 1) + ')';
    case 8: case 9: return '(?:' + disjunction(depth - 1) + ')';
    case 10: return '(?=' + disjunction(depth - 1) + ')';
    case 11: return '(?!' + disjunction(depth - 1) + ')';
    case 12: return pick(['(?<=', '(?<!']) + disjunction(depth - 1) + ')';
    default: return groups ? '\\' + (1 + random(groups)) : 'a';
  }
}
function term(depth) {
  const r = random(14);
  if (r === 0) return pick(['^', '$', '\\b', '\\B']);
  if (r > 6) return atom(depth);
  const lazy = random(3) ? '' : '?';
  if (r > 3 && !inside && loops < 3) {
    loops++;
    const body = [() => escaped(pick(LETTERS)), () => pick(CLASSES), () => '(?:' + letters(1, 3) + ')',
      () => (groups++, '(' + letters(1, 2) + pick(CLASSES) + ')')][random(4)]();
    return '(?:' + body + ')' + pick(['*', '+', '{2,}']) + lazy;
  }
  const before = inside;
  inside = true;
  const a = atom(depth - 1);
  inside = before;
  return /^\(\?[=!<]/.test(a) ? a : '(?:' + a + ')' + pick(['?', '?', '{2}', '{0,2}', '{1,3}']) + lazy;
}
function alternative(depth) { return Array.from({ length: 1 + random(4) }, () => term(depth)).join(''); }
function disjunction(depth) { return Array.from({ length: random(3) ? 1 : 2 + random(5) }, () => alternative(depth)).join('|'); }
function text() { return Array.from({ length: random(40) }, () => pick(LETTERS)).join(''); }

let sum = 0, matches = 0, refused = 0, runs = 0;
function add(s) {
  for (let i = 0; i < s.length; i++) sum = (Math.imul(sum, 31) + s.charCodeAt(i)) >>> 0;
  sum = (Math.imul(sum, 31) + 7) >>> 0;
}
for (let n = 0; n < wanted; n++) {
  groups = loops = 0;
  inside = false;
  const source = disjunction(1 + random(3)), flags = pick(['', '', 'i', 'g', 'm', 's', 'u', 'iu', 'y', 'v', 'gi']);
  let r;
  try { r = new RegExp(source, flags); } catch (e) { refused++; continue; }
  // (Several runs: the first one is of the bytecode, later ones of native code.)
  for (let k = 0; k < 6; k++) {
    const t = k === 5 && loops < 2 ? text().repeat(30) : text();
    r.lastIndex = 0;
    const m = r.exec(t);
    runs++;
    if (m) { matches++; add(m.index + ':' + m.map(String).join(',')); } else add('-');
    if (k === 2) add(t.replace(r, '<$&>'));
    if (k === 3) add(t.split(r).length + '');
  }
}
print('regexp-random: ' + runs + ' runs, ' + matches + ' matches, ' + refused + ' refused, sum ' + sum.toString(16));
