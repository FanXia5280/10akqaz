'use strict';

// 扣点点的纯算法。牌码不变：万0..8、条9..17、筒18..26、东南西北27..30、中发白31..33。
// 本模块不依赖 Page / wx / DOM，同时兼容小程序 require 与 Node require。
const SUIT_CHARS = ['万', '条', '筒'];
const HONOR_CHARS = ['东', '南', '西', '北', '中', '发', '白'];
const UNARY = [0, 1, 3, 7, 15];
const ALL_LENGTHS = Array.from({ length: 15 }, (_, i) => i);
const CACHE_LIMIT = 8192;

function isCode(t) {
  return Number.isInteger(t) && t >= 0 && t < 34;
}

function nameOf(t) {
  if (!isCode(t)) return '';
  return t < 27 ? String(t % 9 + 1) + SUIT_CHARS[Math.floor(t / 9)] : HONOR_CHARS[t - 27];
}

function pointOf(t) {
  if (!isCode(t)) return NaN;
  return t < 27 ? t % 9 + 1 : 10;
}

function suitOf(t) {
  if (!isCode(t)) return '';
  return t < 9 ? 'wan' : t < 18 ? 'tiao' : t < 27 ? 'tong' : t < 31 ? 'feng' : 'zi';
}

function tileInfo(t) {
  if (!isCode(t)) return null;
  const single = t >= 27;
  return {
    code: t,
    num: single ? HONOR_CHARS[t - 27] : String(t % 9 + 1),
    char: single ? '' : SUIT_CHARS[Math.floor(t / 9)],
    suit: suitOf(t),
    single,
    name: nameOf(t),
    point: pointOf(t)
  };
}

// 默认是页面可录入的13/14张。算法内部可显式传入长度/长度数组来检查弃牌后的12张等状态。
function validateTiles(tiles, expectedCount) {
  if (!Array.isArray(tiles)) return { valid: false, message: '手牌必须是牌码数组' };
  const lengths = expectedCount === undefined ? [13, 14]
    : Array.isArray(expectedCount) ? expectedCount : [expectedCount];
  if (lengths.indexOf(tiles.length) < 0) {
    return { valid: false, message: '手牌需为' + lengths.join('或') + '张，当前为' + tiles.length + '张' };
  }
  const counts = new Array(34).fill(0);
  for (const t of tiles) {
    if (!isCode(t)) return { valid: false, message: '牌码必须是0至33的整数' };
    counts[t]++;
    if (counts[t] > 4) return { valid: false, message: nameOf(t) + '最多只能有4张' };
  }
  return { valid: true, message: '' };
}

function toCounts(tiles) {
  const counts = new Array(34).fill(0);
  for (const t of tiles) counts[t]++;
  return counts;
}

function validCounts(counts) {
  if (!Array.isArray(counts) || counts.length !== 34) return false;
  let total = 0;
  for (const c of counts) {
    if (!Number.isInteger(c) || c < 0 || c > 4) return false;
    total += c;
  }
  return total <= 14;
}

function remember(cache, key, value) {
  // 缓存有界，避免小程序长时间反复换牌后持续占用内存；清理不影响计算正确性。
  if (cache.size >= CACHE_LIMIT) cache.clear();
  cache.set(key, value);
  return value;
}

// 对最小非零牌，列出能消耗它的所有合法面子。所有组均升序，避免跨花色顺子。
function meldChoices(counts) {
  let i = 0;
  while (i < counts.length && counts[i] === 0) i++;
  if (i === counts.length) return [];
  const groups = [];
  if (counts[i] >= 3) groups.push([i, i, i]);
  if (i < 27 && i % 9 <= 6 && counts[i + 1] && counts[i + 2]) groups.push([i, i + 1, i + 2]);
  if (i >= 27 && i <= 30) {
    for (let j = i + 1; j <= 30; j++) {
      if (!counts[j]) continue;
      for (let k = j + 1; k <= 30; k++) {
        if (counts[k]) groups.push([i, j, k]);
      }
    }
  }
  if (i === 31 && counts[32] && counts[33]) groups.push([31, 32, 33]);
  return groups;
}

function changeCounts(counts, group, delta) {
  for (const t of group) counts[t] += delta;
}

const meldMemo = new Map();
function canMelds(counts) {
  const key = counts.join('');
  if (meldMemo.has(key)) return meldMemo.get(key);
  if (!counts.some(Boolean)) return true;
  for (const group of meldChoices(counts)) {
    changeCounts(counts, group, -1);
    const ok = canMelds(counts);
    changeCounts(counts, group, 1);
    if (ok) return remember(meldMemo, key, true);
  }
  return remember(meldMemo, key, false);
}

function isSevenPairs(counts) {
  // 14张下所有计数为偶数即七对；四张同牌明确算两对。
  return counts.every(c => c % 2 === 0);
}

function canStandardWin(counts) {
  for (let i = 0; i < 34; i++) {
    if (counts[i] < 2) continue;
    counts[i] -= 2;
    const ok = canMelds(counts);
    counts[i] += 2;
    if (ok) return true;
  }
  return false;
}

function validOpenMeldCount(count) {
  return Number.isInteger(count) && count >= 0 && count <= 4;
}

function canWinCounts(counts, openMeldCount) {
  return (openMeldCount === 0 && isSevenPairs(counts)) || canStandardWin(counts);
}

function canWin(tiles, openMeldCount = 0) {
  if (!validOpenMeldCount(openMeldCount)) return false;
  if (!validateTiles(tiles, 14 - 3 * openMeldCount).valid) return false;
  return canWinCounts(toCounts(tiles), openMeldCount);
}

function compareGroups(a, b) {
  for (let i = 0; i < Math.min(a.length, b.length); i++) {
    if (a[i] !== b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

function formatGroup(group) {
  const first = group[0];
  if (first < 27) return group.map(t => String(t % 9 + 1)).join('') + SUIT_CHARS[Math.floor(first / 9)];
  return group.map(nameOf).join('');
}

function enumerateMelds(counts, groups, result) {
  if (!counts.some(Boolean)) {
    result.push(groups.map(g => g.slice()).sort(compareGroups));
    return;
  }
  for (const group of meldChoices(counts)) {
    changeCounts(counts, group, -1);
    groups.push(group);
    enumerateMelds(counts, groups, result);
    groups.pop();
    changeCounts(counts, group, 1);
  }
}

function analyzeWin(tiles, openMeldCount = 0) {
  if (!validOpenMeldCount(openMeldCount)) return { valid: false, isWin: false, message: '已碰/杠面子数量无效', patterns: [] };
  const check = validateTiles(tiles, 14 - 3 * openMeldCount);
  if (!check.valid) return { valid: false, isWin: false, message: check.message, patterns: [] };
  const counts = toCounts(tiles);
  const patterns = [];
  const ids = new Set();
  if (openMeldCount === 0 && isSevenPairs(counts)) {
    const groups = [];
    let quadCount = 0;
    counts.forEach((c, t) => {
      if (c === 4) quadCount++;
      for (let j = 0; j < c / 2; j++) groups.push([t, t]);
    });
    const labels = ['七对', '豪华七对（1组四张）', '双豪华七对（2组四张）', '三豪华七对（3组四张）'];
    patterns.push({
      id: 'sevenPairs:' + counts.join(''),
      kind: 'sevenPairs',
      label: labels[quadCount],
      quadCount,
      groups,
      pair: null,
      detail: groups.map(formatGroup).join(' ｜ ')
    });
  }
  for (let pair = 0; pair < 34; pair++) {
    if (counts[pair] < 2) continue;
    counts[pair] -= 2;
    const decompositions = [];
    enumerateMelds(counts, [], decompositions);
    counts[pair] += 2;
    for (const groups of decompositions) {
      const id = 'standard:' + pair + ':' + groups.map(g => g.join(',')).join('|');
      if (ids.has(id)) continue;
      ids.add(id);
      patterns.push({
        id,
        kind: 'standard',
        label: '基本胡',
        quadCount: 0,
        groups,
        pair: [pair, pair],
        detail: groups.map(formatGroup).concat(['将 ' + formatGroup([pair, pair])]).join(' ｜ ')
      });
    }
  }
  return { valid: true, isWin: patterns.length > 0, message: patterns.length ? '可以胡牌' : '尚未胡牌', patterns };
}

function findTing(tiles, openMeldCount = 0) {
  if (!validOpenMeldCount(openMeldCount) || !validateTiles(tiles, 13 - 3 * openMeldCount).valid) return [];
  const counts = toCounts(tiles);
  const waits = [];
  for (let t = 0; t < 34; t++) {
    if (counts[t] === 4) continue; // 禁止把不存在的第五张当成胡口。
    counts[t]++;
    if (canWinCounts(counts, openMeldCount)) waits.push(t);
    counts[t]--;
  }
  return waits;
}

// 成牌结构与接炮资格分开：字牌可自摸补三风/中发白组，
// 接炮来牌须能在至少一种合法拆解中用于将、刻子或七对子。
// 同种牌可能同时出现在将与面子中，必须枚举它的每一个可放位置。
function classifyWinningPattern(pattern, code) {
  const winningUses = [];
  function addUse(kind, group, groupIndex) {
    const labels = {
      pair: '补将（' + formatGroup(group) + '）',
      triplet: '补刻子（' + formatGroup(group) + '）',
      sequence: '补顺子（' + formatGroup(group) + '）',
      windGroup: '补三风组（' + formatGroup(group) + '）',
      dragonGroup: '补中发白组',
      sevenPairs: '补七对中的对子（' + formatGroup(group) + '）'
    };
    const canDianpao = pointOf(code) >= 6 && (code < 27 ||
      kind === 'pair' || kind === 'triplet' || kind === 'sevenPairs');
    winningUses.push({
      kind, groupIndex, tileIndex: group.indexOf(code),
      label: labels[kind], canDianpao, canZimo: true
    });
  }
  if (pattern.pair && pattern.pair.indexOf(code) >= 0) addUse('pair', pattern.pair, -1);
  pattern.groups.forEach((group, index) => {
    if (group.indexOf(code) < 0) return;
    const kind = pattern.kind === 'sevenPairs' ? 'sevenPairs'
      : group.every(tile => tile === code) ? 'triplet'
      : code < 27 ? 'sequence' : code <= 30 ? 'windGroup' : 'dragonGroup';
    addUse(kind, group, index);
  });
  // 优先展示能接炮的位置；原手中的同种牌与来牌可交换身份，
  // 但展示时只标出其中一张，不会把原有字牌的将位误当成另一种来牌。
  const winningUse = winningUses.find(use => use.canDianpao) || winningUses[0];
  const canDianpao = winningUses.some(use => use.canDianpao);
  return Object.assign({}, pattern, {
    winningCode: code, winningUses, winningUse, canDianpao, canZimo: true,
    winUseText: '来牌' + nameOf(code) + '：' + winningUse.label + ' · ' +
      (canDianpao ? '可点炮 · 可自摸' : '只能自摸')
  });
}

function findTingDetails(tiles, openMeldCount = 0) {
  if (!validOpenMeldCount(openMeldCount) || !validateTiles(tiles, 13 - 3 * openMeldCount).valid) return [];
  const counts = toCounts(tiles);
  return findTing(tiles, openMeldCount).map(code => {
    const patterns = analyzeWin(tiles.concat([code]), openMeldCount).patterns
      .map(pattern => classifyWinningPattern(pattern, code))
      .sort((a, b) => Number(b.canDianpao) - Number(a.canDianpao));
    const canDianpao = patterns.some(pattern => pattern.canDianpao);
    const winningUse = patterns[0].winningUse;
    const methodReason = code < 27 && pointOf(code) <= 5
      ? nameOf(code) + '是1—5点数字牌，只能自摸。'
      : canDianpao
        ? '来牌' + nameOf(code) + '可用于' + winningUse.label + '，可点炮，也可自摸。'
        : '来牌' + nameOf(code) + '在所有胡法中都只能' +
          (code <= 30 ? '补三风组' : '补中发白组') + '，只能自摸。';
    return {
      code, name: nameOf(code), remaining: 4 - counts[code],
      // 报听仍看点数；即使字牌听口只能自摸，也满足>5点门槛。
      baoTingEligible: pointOf(code) >= 6,
      canDianpao, canZimo: true, methodReason, patterns
    };
  });
}

// === 物理合法的严格标准向听 ===
// 对13/14张，向听 = 13 - 与任一合法14张标准胡牌目标的最大重叠张数。
// 按三个数牌花色、四风、三字独立枚举局部目标，再合并为恰好4面子+1将。
// 目标计数始终<=4，因此不存在“4张拆作刻子+单张，假设还能摸第5张”的虚假听牌。
// 与旧的扫描递归不同，缓存键是完整局部计数，既不遗漏扫描位置，也不提前在0截断14张胡牌。
const targetCatalogs = Object.create(null);
const overlapMemos = { number: new Map(), wind: new Map(), dragon: new Map() };
const standardMemo = new Map();

function packCounts(counts) {
  let low = 0;
  let high = 0;
  for (let i = 0; i < counts.length; i++) {
    if (i < 5) low |= UNARY[counts[i]] << (4 * i);
    else high |= UNARY[counts[i]] << (4 * (i - 5));
  }
  return [low, high];
}

function popcount(value) {
  value -= (value >>> 1) & 0x55555555;
  value = (value & 0x33333333) + ((value >>> 2) & 0x33333333);
  return (((value + (value >>> 4)) & 0x0f0f0f0f) * 0x01010101) >>> 24;
}

function getTargetCatalog(kind) {
  if (targetCatalogs[kind]) return targetCatalogs[kind];
  const size = kind === 'number' ? 9 : kind === 'wind' ? 4 : 3;
  const melds = [];
  for (let i = 0; i < size; i++) melds.push([i, i, i]);
  if (kind === 'number') {
    for (let i = 0; i < 7; i++) melds.push([i, i + 1, i + 2]);
  } else if (kind === 'wind') {
    for (let i = 0; i < 4; i++) {
      for (let j = i + 1; j < 4; j++) {
        for (let k = j + 1; k < 4; k++) melds.push([i, j, k]);
      }
    }
  } else melds.push([0, 1, 2]);

  const counts = new Array(size).fill(0);
  const catalog = Array.from({ length: 10 }, () => []); // 索引=面子数*2+将数。
  const seen = Array.from({ length: 10 }, () => new Set());
  function record(m, h) {
    const index = m * 2 + h;
    const key = counts.join('');
    if (!seen[index].has(key)) {
      seen[index].add(key);
      catalog[index].push(packCounts(counts));
    }
  }
  function visit(m, firstMeld) {
    record(m, 0);
    for (let p = 0; p < size; p++) {
      if (counts[p] > 2) continue;
      counts[p] += 2;
      record(m, 1);
      counts[p] -= 2;
    }
    if (m === 4) return;
    // 非递减面子序消除组顺序排列；不同拆解产生相同目标计数再用seen去重。
    for (let index = firstMeld; index < melds.length; index++) {
      const group = melds[index];
      changeCounts(counts, group, 1);
      if (group.every(t => counts[t] <= 4)) visit(m + 1, index);
      changeCounts(counts, group, -1);
    }
  }
  visit(0, 0);
  targetCatalogs[kind] = catalog;
  return catalog;
}

function blockOverlaps(counts, kind) {
  const key = counts.join('');
  const memo = overlapMemos[kind];
  if (memo.has(key)) return memo.get(key);
  const total = counts.reduce((sum, c) => sum + c, 0);
  if (total === 0) return remember(memo, key, new Array(10).fill(0));
  const packed = packCounts(counts);
  const catalog = getTargetCatalog(kind);
  const result = new Array(10).fill(-Infinity);
  for (let index = 0; index < 10; index++) {
    const targets = catalog[index];
    const upperBound = Math.min(total, Math.floor(index / 2) * 3 + index % 2 * 2);
    for (const target of targets) {
      const overlap = popcount(packed[0] & target[0]) + popcount(packed[1] & target[1]);
      if (overlap > result[index]) result[index] = overlap;
      if (result[index] === upperBound) break;
    }
  }
  return remember(memo, key, result);
}

function stdShanten(counts, openMeldCount = 0) {
  if (!validCounts(counts) || !validOpenMeldCount(openMeldCount)) return Infinity;
  const key = openMeldCount + ':' + counts.join('');
  if (standardMemo.has(key)) return standardMemo.get(key);
  const neededMelds = 4 - openMeldCount;
  const blocks = [
    blockOverlaps(counts.slice(0, 9), 'number'),
    blockOverlaps(counts.slice(9, 18), 'number'),
    blockOverlaps(counts.slice(18, 27), 'number'),
    blockOverlaps(counts.slice(27, 31), 'wind'),
    blockOverlaps(counts.slice(31, 34), 'dragon')
  ];
  let dp = new Array(10).fill(-Infinity);
  dp[0] = 0;
  for (const block of blocks) {
    const next = new Array(10).fill(-Infinity);
    for (let a = 0; a < 10; a++) {
      if (dp[a] === -Infinity) continue;
      for (let b = 0; b < 10; b++) {
        const melds = Math.floor(a / 2) + Math.floor(b / 2);
        const heads = a % 2 + b % 2;
        if (melds > neededMelds || heads > 1 || block[b] === -Infinity) continue;
        const index = melds * 2 + heads;
        next[index] = Math.max(next[index], dp[a] + block[b]);
      }
    }
    dp = next;
  }
  const result = 13 - 3 * openMeldCount - dp[neededMelds * 2 + 1];
  return remember(standardMemo, key, result);
}

function sevenPairsShanten(counts, openMeldCount = 0) {
  if (openMeldCount !== 0 || !validCounts(counts)) return Infinity;
  // 四张当两对，不施加“至少7种牌”的种类惩罚。
  // 目标仍为14张7对：已成的对子保留2张，余下每个奇数单张最多保留1张。
  // 对13/14张恰好简化为6-pairs；对内部12张态则正确处理缺牌（六对子=>1）。
  const pairs = counts.reduce((sum, c) => sum + Math.floor(c / 2), 0);
  const odd = counts.reduce((sum, c) => sum + c % 2, 0);
  return 13 - 2 * pairs - Math.min(odd, 7 - pairs);
}

function shantenOf(tiles, openMeldCount = 0) {
  if (!validOpenMeldCount(openMeldCount) || !validateTiles(tiles, ALL_LENGTHS).valid) return Infinity;
  const counts = toCounts(tiles);
  return Math.min(stdShanten(counts, openMeldCount), sevenPairsShanten(counts, openMeldCount));
}

// === 消耗式留牌评分 ===
// 各块做最优分解再合并，一张牌不能同时计入两个搭子，全手最多计一个“将”加分。
const shapeMemos = { number: new Map(), wind: new Map(), dragon: new Map() };
function blockShapeScore(counts, kind) {
  const key = counts.join('');
  const memo = shapeMemos[kind];
  if (memo.has(key)) return memo.get(key);
  let first = 0;
  while (first < counts.length && !counts[first]) first++;
  if (first === counts.length) return [0, -Infinity];
  const result = [-Infinity, -Infinity];
  function use(group, score, head) {
    changeCounts(counts, group, -1);
    const child = blockShapeScore(counts, kind);
    changeCounts(counts, group, 1);
    if (head) result[1] = Math.max(result[1], child[0] + score);
    else {
      result[0] = Math.max(result[0], child[0] + score);
      result[1] = Math.max(result[1], child[1] + score);
    }
  }
  use([first], 0, false);
  if (counts[first] >= 3) use([first, first, first], 100, false);
  if (counts[first] >= 2) {
    use([first, first], 30, true);
    use([first, first], 10, false);
  }
  if (kind === 'number') {
    if (first <= 6 && counts[first + 1] && counts[first + 2]) use([first, first + 1, first + 2], 100, false);
    if (first <= 7 && counts[first + 1]) use([first, first + 1], first === 0 || first === 7 ? 10 : 20, false);
    if (first <= 6 && counts[first + 2]) use([first, first + 2], 10, false);
  } else {
    for (let j = first + 1; j < counts.length; j++) {
      if (!counts[j]) continue;
      use([first, j], 10, false);
      for (let k = j + 1; k < counts.length; k++) {
        if (counts[k]) use([first, j, k], 100, false);
      }
    }
  }
  return remember(memo, key, result);
}

function handScore(tiles) {
  if (!validateTiles(tiles, ALL_LENGTHS).valid) return -Infinity;
  const counts = toCounts(tiles);
  const blocks = [
    blockShapeScore(counts.slice(0, 9), 'number'),
    blockShapeScore(counts.slice(9, 18), 'number'),
    blockShapeScore(counts.slice(18, 27), 'number'),
    blockShapeScore(counts.slice(27, 31), 'wind'),
    blockShapeScore(counts.slice(31, 34), 'dragon')
  ];
  let noHead = 0;
  let withHead = -Infinity;
  for (const block of blocks) {
    withHead = Math.max(withHead + block[0], noHead + block[1]);
    noHead += block[0];
  }
  return Math.max(noHead, withHead);
}

function suggestDiscard(tiles, options) {
  // 出牌必须在摸牌后按14−3m张分析；13−3m张只查听。
  const openMeldCount = options && options.openMeldCount !== undefined ? options.openMeldCount : 0;
  if (!validOpenMeldCount(openMeldCount) || !validateTiles(tiles, 14 - 3 * openMeldCount).valid) return [];
  // visibleCounts是当前门前手牌【之外】的已知可见数（如本局弃牌与副露），
  // 不含当前手牌。本候选打掉的一张仍在originalCounts中，不会加回牌池。
  const visible = options && options.visibleCounts !== undefined
    ? options.visibleCounts : new Array(34).fill(0);
  if (!Array.isArray(visible) || visible.length !== 34 ||
      Array.from(visible).some(c => !Number.isInteger(c) || c < 0 || c > 4)) return [];
  const originalCounts = toCounts(tiles);
  if (originalCounts.some((count, code) => count + visible[code] > 4)) return [];
  const remainingOf = code => 4 - originalCounts[code] - visible[code];
  const results = [];
  const candidates = Array.from(new Set(tiles)).sort((a, b) => a - b);
  for (const tile of candidates) {
    const rest = tiles.slice();
    rest.splice(rest.indexOf(tile), 1);
    const shanten = shantenOf(rest, openMeldCount);
    const waits = [];
    let remainingCount = 0;
    for (let next = 0; next < 34; next++) {
      const remaining = remainingOf(next);
      if (remaining <= 0) continue;
      if (shantenOf(rest.concat([next]), openMeldCount) < shanten) {
        waits.push(next);
        remainingCount += remaining;
      }
    }
    // tingWaits专供“打出后听哪些”展示。仍列出结构听口，remaining为已知
    // 可见数扣除后的上限（可能为0），避免把结构向听数与牌河距离混为一谈。
    const tingWaits = shanten === 0 ? findTingDetails(rest, openMeldCount).map(wait =>
      Object.assign({}, wait, { remaining: remainingOf(wait.code) })) : [];
    const liveTingWaits = tingWaits.filter(wait => wait.remaining > 0);
    const canBaoTing = liveTingWaits.some(wait => wait.baoTingEligible);
    const pointPotential = waits.reduce((sum, code) => sum + remainingOf(code) * pointOf(code), 0);
    const dianpaoWaits = liveTingWaits.filter(wait => wait.canDianpao);
    const dianpaoPointPotential = dianpaoWaits.reduce((sum, wait) =>
      sum + wait.remaining * pointOf(wait.code), 0);
    results.push({
      tile, shanten, waits, remainingCount, tingWaits, canBaoTing,
      // 结构听口全部见完时，不应仅凭shanten=0压过仍有活路的出牌。
      deadTenpai: shanten === 0 && liveTingWaits.length === 0,
      // 按剩余张数×牌值求辅助权重，不等同最终胡牌得分或概率。
      pointPotential,
      dianpaoPointPotential,
      highestWaitPoint: waits.reduce((max, code) => Math.max(max, pointOf(code)), 0),
      score: handScore(rest), safety: pointOf(tile) <= 5 ? 1 : 0, point: pointOf(tile)
    });
  }
  results.sort((a, b) => {
    // 已见完的结构听牌没有当前可胡张；排序上至少视为1步，仍保留原始shanten供展示。
    const aDistance = a.deadTenpai ? Math.max(1, a.shanten) : a.shanten;
    const bDistance = b.deadTenpai ? Math.max(1, b.shanten) : b.shanten;
    // 同距离先保留可报听出法，再比较有效进张种类；点值权重只作后续辅助。
    return aDistance - bDistance ||
      Number(b.canBaoTing) - Number(a.canBaoTing) ||
      b.waits.length - a.waits.length ||
      b.pointPotential - a.pointPotential ||
      b.dianpaoPointPotential - a.dianpaoPointPotential ||
      b.remainingCount - a.remainingCount ||
      b.score - a.score ||
      b.safety - a.safety ||
      a.point - b.point ||
      a.tile - b.tile;
  });
  return results;
}

module.exports = {
  nameOf,
  pointOf,
  suitOf,
  tileInfo,
  validateTiles,
  canWin,
  analyzeWin,
  findTing,
  findTingDetails,
  shantenOf,
  sevenPairsShanten,
  stdShanten,
  handScore,
  suggestDiscard
};
