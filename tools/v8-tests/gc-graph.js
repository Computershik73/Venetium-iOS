// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// Object graphs built, changed and checked while V8's collector marks and
// moves them: an object lost or taken for dead shows as a wrong value or a
// crash. For d8, with the flags tools/test-v8.sh gives it. Arguments: rounds,
// seed.
'use strict';

const rounds = +(globalThis.arguments[0] || 6);
let seed = +(globalThis.arguments[1] || 1) | 0;
const random = (n) => {
  seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff;
  return (seed >>> 8) % n;
};
const check = (ok, what) => {
  if (!ok) throw new Error('GC test failed: ' + what);
};

// A tree whose nodes know the sum below them; subtrees are replaced all the
// time, so old objects come to point at new ones and garbage is everywhere.
class Node {
  constructor(value) {
    this.value = value;
    this.children = [];
    this.sum = value;
    this.name = 'node ' + value;
    this.parent = null;
  }
}
const makeTree = (depth, width) => {
  const n = new Node(random(1000));
  if (depth > 0) {
    for (let i = 0; i < width; ++i) {
      const c = makeTree(depth - 1, width);
      c.parent = n;
      n.children.push(c);
      n.sum += c.sum;
    }
  }
  return n;
};
const checkTree = (n) => {
  let sum = n.value;
  check(n.name === 'node ' + n.value, 'a node\'s name');
  for (const c of n.children) {
    check(c.parent === n, 'a node\'s parent');
    sum += checkTree(c);
  }
  check(sum === n.sum, 'a tree\'s sum');
  return sum;
};
const changeTree = (root, depth, width) => {
  let n = root;
  let left = depth;
  while (left > 1 && random(4)) {
    n = n.children[random(width)];
    --left;
  }
  const i = random(width);
  const fresh = makeTree(left - 1, width);
  fresh.parent = n;
  let delta = fresh.sum - n.children[i].sum;
  n.children[i].parent = null;
  n.children[i] = fresh;
  for (; n; n = n.parent) n.sum += delta;
};

// Weak maps: a value is alive as long as its key is, and no longer.
const weak = new WeakMap();
let keys = [];
const changeWeak = () => {
  for (let i = 0; i < 400; ++i) {
    const key = {id: random(1 << 20)};
    // (A value that is the next one's key: chains of ephemerons.)
    const value = {of: key.id, next: {id: key.id + 1}};
    weak.set(key, value);
    weak.set(value.next, {of: key.id + 1, text: 'v' + key.id});
    if (keys.length < 6000) keys.push(key); else keys[random(6000)] = key;
  }
};
const checkWeak = () => {
  for (const key of keys) {
    const value = weak.get(key);
    check(value && value.of === key.id, 'a weak map\'s value');
    const last = weak.get(value.next);
    check(last && last.of === key.id + 1 && last.text === 'v' + key.id,
          'a weak map\'s chain');
  }
};

// Large arrays: the large object spaces', young ones too.
let large = [];
const changeLarge = () => {
  for (let i = 0; i < 4; ++i) {
    const n = 40000 + random(90000);
    const a = new Array(n);
    a.stamp = n;
    for (let k = 0; k < n; k += 97) a[k] = {k, n};
    if (large.length < 10) large.push(a); else large[random(10)] = a;
  }
};
const checkLarge = () => {
  for (const a of large) {
    check(a.length === a.stamp, 'a large array\'s length');
    for (let k = 0; k < a.length; k += 97) {
      check(a[k].k === k && a[k].n === a.stamp, 'a large array\'s element');
    }
  }
};

// Queues (left-trimmed in place), strings in ropes and slices, doubles,
// maps that rehash, typed arrays, closures.
const queue = [];
let head = 0;
let tail = 0;
let ropes = [];
let tables = [];
let bytes = [];
let closures = [];
const changeMixed = () => {
  for (let i = 0; i < 3000; ++i) queue.push({at: tail++});
  for (let i = 0; i < 2500; ++i) {
    check(queue.shift().at === head++, 'a queue\'s order');
  }
  for (let i = 0; i < 40; ++i) {
    let s = '';
    const n = 20 + random(60);
    for (let k = 0; k < n; ++k) s += 'piece' + k + (k & 1 ? '\u0436' : '-');
    const item = {n, s, cut: s.slice(5, 40)};
    if (ropes.length < 300) ropes.push(item); else ropes[random(300)] = item;
  }
  const m = new Map();
  const o = {};
  for (let i = 0; i < 700; ++i) {
    m.set('key' + i, {i, half: i / 2});
    o['p' + (i * 9 % 700)] = i * 9 % 700;
  }
  if (tables.length < 20) tables.push({m, o}); else tables[random(20)] = {m, o};
  const b = new Uint8Array(1000 + random(60000));
  for (let i = 0; i < b.length; i += 11) b[i] = i * 13;
  if (bytes.length < 30) bytes.push(b); else bytes[random(30)] = b;
  for (let i = 0; i < 300; ++i) {
    const secret = {i};
    const f = () => secret.i;
    f.expected = i;
    if (closures.length < 3000) closures.push(f);
    else closures[random(3000)] = f;
  }
};
const checkMixed = () => {
  queue.forEach((x, i) => check(x.at === head + i, 'a queue\'s element'));
  for (const {n, s, cut} of ropes) {
    let again = '';
    for (let k = 0; k < n; ++k) again += 'piece' + k + (k & 1 ? '\u0436' : '-');
    check(s === again && cut === again.slice(5, 40), 'a string');
  }
  for (const {m, o} of tables) {
    for (let i = 0; i < 700; ++i) {
      const v = m.get('key' + i);
      check(v.i === i && v.half === i / 2 && o['p' + i] === i, 'a table');
    }
  }
  for (const b of bytes) {
    for (let i = 0; i < b.length; i += 11) {
      check(b[i] === ((i * 13) & 255), 'a typed array');
    }
  }
  for (const f of closures) check(f() === f.expected, 'a closure');
};

const depth = 5;
const width = 6;
let root = makeTree(depth, width);
for (let r = 0; r < rounds; ++r) {
  for (let i = 0; i < 60; ++i) {
    changeTree(root, depth, width);
    if (i % 6 === 0) {
      changeWeak();
      changeMixed();
    }
    if (i % 20 === 0) changeLarge();
  }
  checkTree(root);
  checkWeak();
  checkLarge();
  checkMixed();
}
print('ok');
