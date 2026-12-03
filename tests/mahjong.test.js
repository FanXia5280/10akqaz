'use strict';
// Production JavaScript regression suite, with an independent constructed-hand
// oracle for every physically possible honor-only subhand. No npm dependencies.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const algo = require('../utils/mahjong');
let assertions = 0;
function equal(actual, expected, message) {
  assertions++;
  assert.deepEqual(actual, expected, message);
}
function ok(value, message) { assertions++; assert.ok(value, message); }
function count(tiles) {
  const result = Array(34).fill(0);
  tiles.forEach(t => result[t]++);
  return result;
}
const E = 27, S = 28, W = 29, N = 30, C = 31, F = 32, B = 33;
const seqs = [0,1,2, 11,12,13, 24,25,26];
const fixtures = [
  ['四风单骑', [E,S,N,W].concat(seqs), [E,S,W,N]],
  ['中和白刻可重组', [C,B,B,B].concat(seqs), [C,F]],
  ['中发白白白对倒', [C,F,B,B,B,7,7,0,1,2,11,12,13], [7,B]],
  ['双风组与双中发白', [E,E,S,S,W,W,C,C,F,F,B,B,N], [E,S,W,N]],
  ['风组相互换位', [1,1,2,3,4,10,11,12,E,E,S,S,W], [W,N]],
  ['复杂四风与八万', [S,S,W,W,E,N,1,E,2,3,7,7,S], [7,E,S,W,N]]
];

console.time('regression');
for (const [label, tiles, waits] of fixtures) {
  equal(algo.findTing(tiles), waits, label);
  equal(algo.shantenOf(tiles), 0, label + '向听0');
  for (const t of waits) {
    equal(algo.canWin(tiles.concat(t)), true, label + '可胡');
    equal(algo.shantenOf(tiles.concat(t)), -1, label + '已胡向听-1');
  }
}

const pairCases = [
  [[E,E,S,S,W,W,N,N,C,C,F,F,B,B], 0],
  [[E,E,E,E,S,S,W,W,N,N,C,C,F,F], 1],
  [[E,E,E,E,S,S,S,S,C,C,F,F,B,B], 2],
  [[E,E,E,E,C,C,C,C,B,B,B,B,N,N], 3]
];
for (const [tiles, quadCount] of pairCases) {
  const win = algo.analyzeWin(tiles);
  ok(win.valid && win.isWin, '七对可胡 ' + quadCount);
  const pairPattern = win.patterns.find(p => p.kind === 'sevenPairs');
  ok(pairPattern, '七对拆解存在 ' + quadCount);
  equal(pairPattern.quadCount, quadCount, '四张组数');
  equal(pairPattern.groups.length, 7, '七对拆成七个对子');
  equal(algo.shantenOf(tiles), -1, '七对胡牌向听');
  const short = tiles.slice(0,-1);
  ok(algo.findTing(short).includes(tiles[13]), '豪华七对单张听口');
  equal(algo.sevenPairsShanten(count(short)), 0, '七对听牌向听');
}

// This shape used to win only by drawing a physically nonexistent fifth 1万.
const deadWait = [0,0,0,0,10,11,12,13,14,15,E,E,E];
equal(algo.findTing(deadWait).includes(0), false, '排除第五张听口');
equal(algo.canWin(deadWait.concat(0)), false, '排除第五张胡牌');
ok(algo.shantenOf(deadWait) > 0, '第五张死听不能算向听0');
equal(algo.canWin([0,1,2]), false, '胡牌必须14张');
equal(algo.findTing([0,1,2]), [], '听牌必须13张');
const oneOpenMeldWin=[0,1,2,9,10,11,18,19,20,E,E];
const oneOpenMeldTing=oneOpenMeldWin.slice(0,-1);
equal(algo.canWin(oneOpenMeldWin,1),true,'一副副露时按11张门前牌判胡');
equal(algo.analyzeWin(oneOpenMeldWin,1).isWin,true,'副露状态下分析基本胡拆解');
equal(algo.findTing(oneOpenMeldTing,1),[E],'一副副露时按10张门前牌查听');
equal(algo.shantenOf(oneOpenMeldTing,1),0,'一副副露的10张单骑距听0');
equal(algo.shantenOf(oneOpenMeldWin,1),-1,'一副副露的11张胡牌距听-1');
for (const bad of [[-1], [34], [NaN], [1.5], [null], ['1'], null]) {
  equal(algo.validateTiles(bad).valid, false, '拒绝非法编码');
}

// Arrival identity matters: a different honor in the existing hand being the
// pair does not make a new wind/dragon mixed-group tile eligible for discard win.
const screenshotHand = [4,5,6,20,21,22,E,E,S,W,C,F,B];
equal(algo.findTing(screenshotHand), [E,N], '用户截图仅听东和北');
const screenshotWaits = algo.findTingDetails(screenshotHand);
const eastWait = screenshotWaits.find(w=>w.code===E);
const northWait = screenshotWaits.find(w=>w.code===N);
ok(eastWait.canDianpao && eastWait.canZimo, '截图来东能作将，可接炮也可自摸');
ok(!northWait.canDianpao && northWait.canZimo, '截图来北只能补南西北，只能自摸');
ok(northWait.patterns.every(p=>p.winningUses.every(u=>u.kind==='windGroup')), '北不借用原有东将的资格');
ok(eastWait.patterns.some(p=>p.winningUses.some(u=>u.kind==='pair') && p.winningUses.some(u=>u.kind==='windGroup')), '同种东可放将或三风组，采用可接炮用途');
const dragonWaits = algo.findTingDetails(fixtures[1][1]);
ok(dragonWaits.find(w=>w.code===C).canDianpao, '中白白白来中补将可接炮');
ok(!dragonWaits.find(w=>w.code===F).canDianpao, '中白白白来发补中发白只能自摸');
const whiteWait = algo.findTingDetails(fixtures[2][1]).find(w=>w.code===B);
ok(whiteWait.canDianpao, '同种白可入白刻或中发白，存在刻子用途可接炮');
ok(whiteWait.patterns.some(p=>p.winningUses.some(u=>u.kind==='triplet') && p.winningUses.some(u=>u.kind==='dragonGroup')), '检查同一拆解中同种牌的全部位置');
const onlyWindDraw = [E,S].concat(seqs,[4,4]);
const onlyDragonDraw = [C,F].concat(seqs,[4,4]);
for(const hand of [onlyWindDraw,onlyDragonDraw]) {
  const waits=algo.findTingDetails(hand);
  ok(waits.length>0 && waits.every(w=>!w.canDianpao && w.canZimo), '仅补字组的整手听口都只能自摸');
  ok(waits.every(w=>w.baoTingEligible), '自摸字牌听口仍满足报听点数门槛');
}
const tripletHand=[E,E,S,S,S,0,1,2,11,12,13,4,4];
const tripletWait=algo.findTingDetails(tripletHand).find(w=>w.code===E);
ok(tripletWait.canDianpao && tripletWait.patterns.some(p=>p.winningUses.some(u=>u.kind==='triplet')), '风牌补刻子可接炮');
const crossPatternHand=[E,E,S,S,S,W,W,W,0,1,2,B,B];
const crossPatternWait=algo.findTingDetails(crossPatternHand).find(w=>w.code===E);
ok(crossPatternWait.canDianpao && crossPatternWait.patterns.some(p=>p.canDianpao) && crossPatternWait.patterns.some(p=>!p.canDianpao),'跨全部拆解取存在的合格来牌用途');
ok(crossPatternWait.patterns[0].canDianpao,'优先展示可接炮的拆解以解释总体资格');
const numericSequenceHand=[0,1,2,9,10,11,18,19,20,6,7,E,E];
for(const code of [5,8]) {
  const wait=algo.findTingDetails(numericSequenceHand).find(w=>w.code===code);
  ok(wait && wait.canDianpao, '6或9万补数字顺子仍可接炮，不套用字组限制');
}
for(const [tiles] of pairCases) {
  const wait=algo.findTingDetails(tiles.slice(0,-1)).find(w=>w.code===tiles[13]);
  ok(wait.canDianpao && wait.patterns.some(p=>p.kind==='sevenPairs' && p.canDianpao), '七对系列补字牌对子可接炮');
}
for (const wait of algo.findTingDetails(fixtures[0][1])) {
  ok(wait.canDianpao && wait.canZimo, '四风单骑每张来牌都能作将，可点炮且自摸');
  equal(wait.remaining, 3, '四风单骑剩3张');
}
// Numeric 1-5 self-draw only; numeric 6-9 can capture even in sequences.
const low = [0,1,2,9,10,11,18,19,20,E,E,E,4];
const high = [0,1,2,9,10,11,18,19,20,E,E,E,7];
const lowWait = algo.findTingDetails(low).find(w => w.code === 4);
const highWait = algo.findTingDetails(high).find(w => w.code === 7);
ok(lowWait && !lowWait.canDianpao && lowWait.canZimo, '5万只能自摸');
ok(highWait && highWait.canDianpao && highWait.canZimo, '8万可点炮可自摸');

function verifyPatterns(tiles, expectedWin) {
  const analyzed = algo.analyzeWin(tiles);
  equal(analyzed.isWin, expectedWin, '拆解和胡牌判定一致');
  const unique = new Set();
  for (const p of analyzed.patterns) {
    equal(count(p.groups.flat().concat(p.pair || [])), count(tiles), '拆解不丢牌不复用牌');
    const canonical = p.kind + '|' + p.groups.map(g => g.join(',')).sort().join(';') + '|' + (p.pair || []).join(',');
    ok(!unique.has(canonical), '去除面子排列重复');
    unique.add(canonical);
    if (p.kind === 'standard') {
      equal(p.groups.length, 4, '基本胡4面子');
      equal(p.pair.length, 2, '基本胡1将');
      for (const g of p.groups) {
        const suited = g[0] < 27 && Math.floor(g[0]/9) === Math.floor(g[2]/9) && g[1] === g[0]+1 && g[2] === g[1]+1;
        const triplet = g.every(t => t === g[0]);
        const winds = new Set(g).size === 3 && g.every(t => t >= E && t <= N);
        const dragons = g.join(',') === [C,F,B].join(',');
        ok(g.length === 3 && (suited || triplet || winds || dragons), '每组是合法面子');
      }
      equal(p.pair[0], p.pair[1], '将两张相同');
    } else {
      equal(p.groups.length, 7, '七对有7对');
      for (const g of p.groups) ok(g.length === 2 && g[0] === g[1], '七对每组两张相同');
    }
  }
}
for (const [tiles] of pairCases) verifyPatterns(tiles, true);
for (const [,tiles,waits] of fixtures) for (const t of waits) verifyPatterns(tiles.concat(t), true);
// Three copies of 中发白 can decompose as three mixed groups or three triplets.
const dragonMulti = [C,C,C,F,F,F,B,B,B,0,1,2,E,E];
verifyPatterns(dragonMulti, true);
ok(algo.analyzeWin(dragonMulti).patterns.length >= 2, '中发白刻子与混组三重组全部展示');
const windMulti = [E,E,E,S,S,S,W,W,W,0,1,2,B,B];
ok(algo.analyzeWin(windMulti).patterns.length >= 2, '风刻子与三风组全部展示');

// Build the honor oracle by construction, in the opposite direction to checking
// the hand: choose 0..4 legal melds, then add a pair. Store *all* decompositions.
const honorMelds = Array.from({length:7},(_,i)=>[i,i,i]);
for (let a=0;a<4;a++) for(let b=a+1;b<4;b++) for(let c=b+1;c<4;c++) honorMelds.push([a,b,c]);
honorMelds.push([4,5,6]);
const honorWins = new Map();
const honorCaptureTargets = new Map();
const partial = Array(7).fill(0);
function buildHonorTargets(left, from, groups) {
  if (left === 0) {
    for (let p=0;p<7;p++) {
      if (partial[p] > 2) continue;
      partial[p] += 2;
      const key = partial.join('');
      const signature = groups.map(g=>g.join('')).sort().join('|') + ':p' + p;
      if (!honorWins.has(key)) honorWins.set(key, new Set());
      honorWins.get(key).add(signature);
      if (!honorCaptureTargets.has(key)) honorCaptureTargets.set(key, new Set());
      const eligible = honorCaptureTargets.get(key);
      eligible.add(p);
      for (const group of groups) if (group.every(t=>t===group[0])) eligible.add(group[0]);
      partial[p] -= 2;
    }
    return;
  }
  for (let i=from;i<honorMelds.length;i++) {
    const g = honorMelds[i];
    g.forEach(t=>partial[t]++);
    if (partial.every(n=>n<=4)) buildHonorTargets(left-1,i,groups.concat([g]));
    g.forEach(t=>partial[t]--);
  }
}
for(let k=0;k<=4;k++) buildHonorTargets(k,0,[]);
function honorOracle(c) {
  if (honorWins.has(c.join(''))) return true;
  const sum = c.reduce((s,n)=>s+n,0);
  const numericMelds = (14-sum)/3;
  return c.every(n=>n%2===0) && numericMelds%2===0;
}
function filler(c) {
  const sum = c.reduce((s,n)=>s+n,0);
  const tiles=[];
  for(let i=0;i<(14-sum)/3;i++) tiles.push(0,1,2);
  c.forEach((n,i)=>{ for(let j=0;j<n;j++) tiles.push(27+i); });
  return tiles;
}
let honorHands=0, honorTingHands=0, multiChecks=0, honorCaptureChecks=0;
const c = Array(7).fill(0);
function exhaust(i,sum) {
  if (sum>14) return;
  if (i<7) { for(let n=0;n<=4;n++){c[i]=n;exhaust(i+1,sum+n);} return; }
  if(sum>=2 && sum%3===2) {
    const tiles = filler(c);
    equal(algo.canWin(tiles), honorOracle(c), '荣牌穷举 ' + c.join(''));
    honorHands++;
    // Check all decompositions for every all-honor winning shape. Numeric
    // filler can have its own alternate triplets, so it is deliberately absent.
    if(sum===14 && honorWins.has(c.join(''))) {
      const result = algo.analyzeWin(tiles);
      equal(result.patterns.filter(p=>p.kind==='standard').length, honorWins.get(c.join('')).size, '荣牌全部拆解数量 ' + c.join(''));
      multiChecks++;
    }
  }
  if(sum<=13 && sum%3===1) {
    const tiles=[];
    for(let j=0;j<(13-sum)/3;j++) tiles.push(0,1,2);
    c.forEach((n,t)=>{ for(let j=0;j<n;j++) tiles.push(27+t); });
    const expected=[];
    const expectedCapture=new Map();
    for(let t=0;t<7;t++) {
      if(c[t]===4) continue;
      c[t]++;
      if(honorOracle(c)) {
        expected.push(t+27);
        const numericMelds=(14-c.reduce((s,n)=>s+n,0))/3;
        const sevenPairs=c.every(n=>n%2===0) && numericMelds%2===0;
        const eligible=honorCaptureTargets.get(c.join(''));
        expectedCapture.set(t+27, sevenPairs || !!eligible && eligible.has(t));
      }
      c[t]--;
    }
    const actualDetails=algo.findTingDetails(tiles).filter(wait=>wait.code>=27);
    const actual=actualDetails.map(wait=>wait.code);
    equal(actual, expected, '荣牌听口穷举 ' + c.join(''));
    for(const wait of actualDetails) {
      equal(wait.canDianpao,expectedCapture.get(wait.code),'独立目标来牌角色接炮穷举 '+c.join('')+':'+wait.code);
      equal(wait.canZimo,true,'成牌字口始终保留自摸');
      equal(wait.baoTingEligible,true,'字口报听门槛不受接炮限制');
      equal(wait.patterns.some(p=>p.canDianpao),wait.canDianpao,'接炮扫描所有拆解');
      honorCaptureChecks++;
    }
    if (honorTingHands % 101 === 0) {
      const allWaits = algo.findTing(tiles);
      equal(algo.shantenOf(tiles) === 0, allWaits.length > 0, '向听与物理可摸听口一致');
    }
    honorTingHands++;
  }
}
exhaust(0,0);

// Seeded random, physically legal complete deck hands; confirms the independent
// constructed honor checks also hold when mixed with numeric suits.
let seed=20261127;
function random(){ seed=(Math.imul(seed,1664525)+1013904223)>>>0; return seed/4294967296; }
for(let n=0;n<160;n++) {
  const tiles=[], counts=Array(34).fill(0);
  while(tiles.length<14){ const t=Math.floor(random()*34);if(counts[t]<4){counts[t]++;tiles.push(t);} }
  equal(algo.shantenOf(tiles)===-1, algo.canWin(tiles), '随机14张向听与胡牌一致');
  const thirteen=tiles.slice(0,13);
  equal(algo.shantenOf(thirteen)===0, algo.findTing(thirteen).length>0, '随机13张向听与听牌一致');
  const reversed=thirteen.slice().reverse();
  equal(algo.findTing(reversed), algo.findTing(thirteen), '听口不依赖录入顺序');
}

const adviceHand = [0,1,2,3,4,5,6,7,8,26,26,9,E];
equal(algo.suggestDiscard(adviceHand), [], '13张未摸牌只查听，不去成12张计算建议');
const fourteenAdvice = adviceHand.concat(N);
console.time('14-tile advice');
const suggestions = algo.suggestDiscard(fourteenAdvice);
console.timeEnd('14-tile advice');
equal(suggestions.length, new Set(fourteenAdvice).size, '摸牌后所有14张的不同出牌均分析');
ok(suggestions.some(r=>r.tile===E), '原手字牌参与出牌候选');
ok(suggestions.some(r=>r.tile===N), '新摸北风也可摸切');
for(const row of suggestions) {
  const originalCounts=count(fourteenAdvice);
  const rest=fourteenAdvice.slice();rest.splice(rest.indexOf(row.tile),1);
  equal(row.shanten,algo.shantenOf(rest),'建议向听基于14减1的完整13张');
  equal(row.remainingCount,row.waits.reduce((s,t)=>s+4-originalCounts[t],0),'剩张扣除当前14含将弃牌');
  ok(row.waits.every(t=>originalCounts[t]<4),'建议不包含第五张');
  equal(row.canBaoTing,row.tingWaits.some(w=>w.remaining>0&&w.baoTingEligible),'出牌后报听按活的高点口');
  if(row.shanten===0) {
    equal(row.tingWaits.map(w=>w.code),algo.findTing(rest),'打出后展示这13张的全部听口');
    for(const wait of row.tingWaits)equal(wait.remaining,4-originalCounts[wait.code],'听口不把已弃候选算回牌池');
  } else equal(row.tingWaits.length,0,'离听较远时不伪造直接胡口');
}
for(let i=1;i<suggestions.length;i++)ok(suggestions[i-1].shanten<=suggestions[i].shanten,'建议首先按打出后向听排序');
const discardOneBamboo=suggestions.find(row=>row.tile===9);
equal(discardOneBamboo.shanten,0,'摸北后打1条得到13张听牌');
ok(discardOneBamboo.tingWaits.some(w=>w.code===S) && discardOneBamboo.tingWaits.some(w=>w.code===W),'新摸北和东组成三风听南西');
const visible=Array(34).fill(0);visible[S]=4;
const depleted=algo.suggestDiscard(fourteenAdvice,{visibleCounts:visible}).find(row=>row.tile===9);
ok(!depleted.waits.includes(S),'额外已见完的南风不计进张');
equal(depleted.tingWaits.find(w=>w.code===S).remaining,0,'结构南风听口标记已见完');
visible[N]=4;
equal(algo.suggestDiscard(fourteenAdvice,{visibleCounts:visible}),[],'拒绝当前手牌加外部可见超过四张');

// Screenshot regression: 3万 produces more live wait kinds and higher
// point-weighted live value than 7万, although its raw ukeire count is lower.
const screenshotAdviceHand=[2,4,5,6,6,E,S,S,S,W,N,N,N,3];
const screenshotAdvice=algo.suggestDiscard(screenshotAdviceHand);
const discardThree=screenshotAdvice.find(row=>row.tile===2);
const discardSeven=screenshotAdvice.find(row=>row.tile===6);
equal(screenshotAdvice[0].tile,2,'截图手牌首推打3万而不是7万');
equal([discardThree.waits.map(algo.nameOf),discardThree.remainingCount],[["7万","东","南","西","北"],10],'打3万得到5种、10张有效听口');
equal([discardSeven.waits.map(algo.nameOf),discardSeven.remainingCount],[["2万","5万","8万"],11],'打7万虽有11张但只有3种有效听口');
equal([discardThree.pointPotential,discardThree.dianpaoPointPotential,discardThree.highestWaitPoint],[94,34,10],'打3万活听口点值潜力更高');
equal([discardSeven.pointPotential,discardSeven.dianpaoPointPotential,discardSeven.highestWaitPoint],[55,32,8],'打7万活听口点值潜力较低');

// Reporting eligibility must outrank raw point weight. Two discarded 6筒
// leave one live high-point wait, while the wider low-only route cannot report.
const reportPriorityHand=[4,4,4,18,18,18,19,19,19,20,20,20,21,23];
const reportPriorityVisible=Array(34).fill(0);reportPriorityVisible[23]=2;
equal(algo.canWin(reportPriorityHand),false,'报听排序复现是未胡14张，会实际进入建议页面');
const reportPriorityAdvice=algo.suggestDiscard(reportPriorityHand,{visibleCounts:reportPriorityVisible});
const reportableDiscard=reportPriorityAdvice.find(row=>row.tile===18);
const lowOnlyDiscard=reportPriorityAdvice.find(row=>row.tile===23);
equal([reportableDiscard.shanten,reportableDiscard.canBaoTing,reportableDiscard.pointPotential],[0,true,26],'打1筒仍有5筒和6筒活口，可报听且权重26');
equal([lowOnlyDiscard.shanten,lowOnlyDiscard.canBaoTing,lowOnlyDiscard.pointPotential],[0,false,38],'打6筒虽然权重38，但仅有1—5点听口不能报听');
equal(reportPriorityAdvice[0].tile,18,'相同向听下优先推荐可报听的打1筒');
ok(reportPriorityAdvice.indexOf(reportableDiscard)<reportPriorityAdvice.indexOf(lowOnlyDiscard),'可报听出法排在点值更高的不可报听出法前');

// With the same distance and reporting eligibility, the documented policy
// prefers more effective tile kinds before using their point-weighted value.
const waitKindsPriorityHand=[16,16,15,16,17,5,13,5,E,W,N,22,23,24];
equal(algo.canWin(waitKindsPriorityHand),false,'进张种类排序复现是未胡14张');
const waitKindsPriorityAdvice=algo.suggestDiscard(waitKindsPriorityHand);
const widerDiscard=waitKindsPriorityAdvice.find(row=>row.tile===13);
const heavierDiscard=waitKindsPriorityAdvice.find(row=>row.tile===17);
equal([widerDiscard.shanten,widerDiscard.canBaoTing,widerDiscard.waits,widerDiscard.pointPotential],[0,true,[5,16],20],'打5条听6万与8条，两种活口、权重20');
equal([heavierDiscard.shanten,heavierDiscard.canBaoTing,heavierDiscard.waits,heavierDiscard.pointPotential],[0,true,[14],24],'打9条仅听6条，一种活口、权重24');
equal(waitKindsPriorityAdvice[0].tile,13,'同为可报听时优先进张种类更多的打5条');
ok(waitKindsPriorityAdvice.indexOf(widerDiscard)<waitKindsPriorityAdvice.indexOf(heavierDiscard),'进张种类优先于点值权重');

// A structurally tenpai candidate whose only waits are all visible must not
// outrank a live route merely because its raw shanten is zero.
const deadTenpaiHand=[0,1,2,3,4,5,9,10,11,E,E,24,25,B];
const deadTenpaiVisible=Array(34).fill(0);deadTenpaiVisible[23]=4;deadTenpaiVisible[26]=4;
const liveAfterDead=algo.suggestDiscard(deadTenpaiHand,{visibleCounts:deadTenpaiVisible});
ok(liveAfterDead[0].tile!==B,'已见完的白板死听不应作为首推');
ok(!liveAfterDead[0].deadTenpai && liveAfterDead[0].remainingCount>0,'首推保留可用进张');
ok(liveAfterDead.some(row=>row.tile===B&&row.shanten===0&&row.deadTenpai),'保留死听结构信息但标记为不可用');

// The actual Page runs in a tiny wx host. Calls are recorded so a regression
// cannot quietly reintroduce pre-draw, twelve-tile discard recommendations.
async function pageChecks() {
  let options;
  const toasts=[],adviceCalls=[],adviceOptionsCalls=[],shareMenuCalls=[];
  const context = {
    require: id => {
      equal(id,'../../utils/mahjong','页面复用生产算法');
      return Object.assign({},algo,{suggestDiscard:(tiles,...args)=>{
        const options=args[0];
        if(!options || options.openMeldCount===undefined) {
          adviceCalls.push(tiles.slice());
          adviceOptionsCalls.push(options ? JSON.parse(JSON.stringify(options)) : undefined);
        }
        return algo.suggestDiscard(tiles,...args);
      }});
    },
    Page: definition => {options=definition;},
    wx: {
      showShareMenu: data => shareMenuCalls.push(data),
      showToast: data => toasts.push(data.title),
      createSelectorQuery: () => {
        const q={select:()=>q,boundingClientRect:()=>q,selectViewport:()=>q,scrollOffset:()=>q,exec:cb=>cb([null,null])};return q;
      },
      pageScrollTo:()=>{}
    },
    console, setTimeout, clearTimeout
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../pages/index/index.js'),'utf8'),context);
  const friendShare=options.onShareAppMessage();
  equal(friendShare.title,'永济扣点点麻将听牌器','好友分享使用产品标题');
  equal(friendShare.path,'/pages/index/index','好友分享回到首页且不携带手牌状态');
  equal(friendShare.imageUrl,'/assets/share-cover.png','好友分享使用固定封面');
  const timelineShare=options.onShareTimeline();
  equal(timelineShare.title,'永济扣点点麻将听牌器｜摸牌出牌助手','朋友圈使用独立标题');
  equal(timelineShare.query,'','朋友圈分享不携带牌局状态');
  equal(timelineShare.imageUrl,'/assets/share-cover-timeline.png','朋友圈分享使用方形固定封面');
  const pageWxml=fs.readFileSync(path.join(__dirname,'../pages/index/index.wxml'),'utf8');
  ok(/<button[^>]*open-type="share"/.test(pageWxml),'首页提供微信原生分享按钮');
  ok(fs.existsSync(path.join(__dirname,'../assets/share-cover.png')),'好友分享封面已加入小程序资源');
  ok(fs.existsSync(path.join(__dirname,'../assets/share-cover-timeline.png')),'朋友圈方形封面已加入小程序资源');
  const page=Object.assign({},options,{data:JSON.parse(JSON.stringify(options.data))});
  page.onLoad();
  equal(shareMenuCalls.length,1,'页面加载时启用微信分享菜单');
  equal(shareMenuCalls[0].withShareTicket,false,'分享不申请群聊数据票据');
  equal(shareMenuCalls[0].menus.join(','),'shareAppMessage,shareTimeline','启用好友与朋友圈分享入口');
  page.setData=function(data,cb){
    for(const [key,value] of Object.entries(data)) {
      if(key==='result.waits')this.data.result.waits=value;else this.data[key]=value;
    }
    if(cb)cb();
  };
  const event=dataset=>({currentTarget:{dataset}});
  const pick=code=>page.onPick(event({code}));
  const settle=()=>new Promise(resolve=>setTimeout(resolve,35));
  const load=async hand=>{page.onClear();hand.forEach(pick);await settle();};
  const codes=()=>Array.from(page.data.hand,t=>t.code);
  const discards=()=>Array.from(page.data.discards,t=>({uid:t.uid,code:t.code,name:t.name}));
  const historyCodes=()=>Array.from(page.data.discards,t=>t.code);
  const pickerTile=code=>page.data.groups.flatMap(group=>group.tiles).find(tile=>tile.code===code);
  const checkHistory=(expected,label)=>{
    equal(historyCodes(),expected,label+'按确认时间保留弃牌');
    equal(Array.from({length:34},(_,code)=>pickerTile(code).discardedCount),count(expected),label+'弃牌计数来自完整历史');
    ok(discards().every(tile=>Number.isInteger(tile.uid)&&tile.name===algo.nameOf(tile.code)),label+'历史保留实体uid和牌名');
    equal(new Set(discards().map(tile=>tile.uid)).size,expected.length,label+'每张弃牌实体只记录一次');
  };
  for(let i=0;i<5;i++)pick(E);
  equal(page.data.hand.length,4,'页面拒绝第五张');
  ok(toasts.some(t=>t.includes('4')),'第五张提示');
  await load(fixtures[0][1]);
  equal(page.data.hand.length,13,'初始手牌固定13张');
  equal(page.data.drawnTile,null,'未摸牌时独立槽为空');
  equal(page.data.result.mode,'ting','13张自动查听');
  equal(adviceCalls.length,0,'13张已听时不提前给出牌建议');
  equal(page.data.result.waits.length,4,'四风单骑保留四个听口');
  page.onOpenWaitModal(event({code:E}));
  equal(page.data.waitModal,E,'打开对应听口的拆解弹窗');
  pick(E);
  equal(page.data.hand.length,13,'摸牌不并入手牌区');
  equal(page.data.drawnTile.code,E,'第14张单独放摸牌槽');
  await settle();
  equal(page.data.result.mode,'win','本次摸牌完成结构即显示自摸成牌');
  equal(page.data.result.winningTile.uid,page.data.drawnTile.uid,'成牌结果知道实际摸牌身份');
  page.onClearDraw();await settle();
  equal(page.data.result.mode,'ting','清除摸牌恢复当前13张听口');
  for(const hand of [screenshotHand,onlyWindDraw,onlyDragonDraw]) {
    await load(hand);
    equal(page.data.result.mode,'ting','新规则页面显示当前13张听口');
    equal(page.data.result.canBaoTing,true,'纯自摸字口仍可报听');
    for(const wait of page.data.result.waits)for(const pattern of wait.patterns) {
      const highlighted=pattern.groups.flatMap(g=>g.tiles).concat(pattern.pair||[]).filter(tile=>tile.isWinning);
      equal(highlighted.length,1,'每种拆解只标记一张来牌');
      equal(highlighted[0].code,wait.code,'标记实际来牌种类');
    }
    if(hand===screenshotHand) {
      equal(page.data.result.waits.find(w=>w.code===E).methodsText,'可点炮 · 可自摸','截图东风资格');
      equal(page.data.result.waits.find(w=>w.code===N).methodsText,'只能自摸','截图北风资格');
      pick(N);await settle();
      equal(page.data.result.mode,'win','摸北能自摸成牌');
      equal(page.data.result.canDianpao,false,'摸北不误标可接炮');
    } else ok(page.data.result.waits.every(w=>w.methodsText==='只能自摸'),'纯自摸字口不误标可接炮');
  }

  // Validate the open-meld actions through the actual Page, including turn
  // timing, replacement draws, and the four-tile physical limit.
  const findCall=(action,code)=>page.data.callOptions.find(item=>item.action===action&&item.code===code);
  const pengHand=[E,E,0,1,2,9,10,11,18,19,20,3,4];
  await load(pengHand);
  ok(findCall('peng',E),'两张东且外部仍有一张时提供碰选项');
  equal(findCall('anKong',E),undefined,'未摸牌时不提供暗杠操作');
  page.onQuickMeld(event({action:'peng',code:E}));await settle();
  equal(page.data.melds.length,1,'碰牌记录一副副露');
  equal(page.data.melds[0].type,'peng','碰副露类型正确');
  equal(Array.from(page.data.melds[0].codes),[E,E,E],'碰副露记录三张实体牌码');
  equal(page.data.hand.length,11,'碰后待打一张时门前暂多一张');
  equal(page.data.callNeedsDiscard,true,'碰后进入确认出牌状态');
  equal(page.data.result.mode,'advice','碰后按一副副露计算出牌建议');
  equal(page.data.callOptions.length,0,'碰后须先打牌才继续展示操作');
  const pengDiscardUid=page.data.hand.find(tile=>tile.code===4).uid;
  page.onChooseDiscard(event({uid:pengDiscardUid}));page.onConfirmDiscard();await settle();
  equal(codes().length,10,'碰后确认一张出牌回到副露对应门前张数');
  equal(historyCodes(),[4],'碰后打出的实体加入弃牌历史');
  page.onUndoDiscard();await settle();
  equal(page.data.callNeedsDiscard,true,'撤销碰后出牌恢复待打阶段');
  equal(page.data.melds.length,1,'撤销碰后出牌保留已碰副露');
  page.onConfirmDiscard();await settle();
  equal(historyCodes(),[4],'重做确认只记录一次碰后出牌');
  pick(E);await settle();
  ok(findCall('addedKong',E),'碰后摸到第四张东时提供加杠');
  page.onQuickMeld(event({action:'addedKong',code:E}));await settle();
  equal(page.data.melds[0].type,'addedKong','加杠升级原碰副露');
  equal(Array.from(page.data.melds[0].codes),[E,E,E,E],'加杠副露共四张');
  equal(page.data.awaitingSupplement,true,'加杠后进入补张阶段');
  equal(page.data.drawnTile,null,'加杠使用第四张并清空旧摸牌槽');
  equal(page.data.callOptions.length,0,'补张前不出现可执行的重复碰杠项');
  pick(B);await settle();
  equal(page.data.result.mode,'advice','加杠补张后进入14等效牌出牌建议');
  page.onChooseDiscard(event({source:'draw'}));page.onConfirmDiscard();await settle();
  equal(page.data.hand.length,10,'加杠补张后确认出牌回到门前基准数');
  equal(page.data.melds[0].codes.length,4,'加杠后补张不改变副露实体数');

  page.onClear();await settle();
  const fourOpenMelds=[
    {id:9001,type:'peng',code:E,label:'碰',codes:[E,E,E]},
    {id:9002,type:'anKong',code:S,label:'暗杠',codes:[S,S,S,S]},
    {id:9003,type:'anKong',code:W,label:'暗杠',codes:[W,W,W,W]},
    {id:9004,type:'anKong',code:N,label:'暗杠',codes:[N,N,N,N]}
  ];
  page.setData({
    hand:[Object.assign({uid:9000},algo.tileInfo(0))],
    drawnTile:Object.assign({uid:9005},algo.tileInfo(E)),
    melds:fourOpenMelds,discards:[],callNeedsDiscard:false,awaitingSupplement:false,selectedDiscard:null
  });
  page.computeResult();await settle();
  equal(Array.from(page.data.callOptions,item=>item.action),['addedKong'],'已有四副时只保留可升级碰牌的加杠');
  page.onQuickMeld(event({action:'addedKong',code:E}));await settle();
  equal(page.data.melds.length,4,'已有四副加杠不创建第五副');
  equal(page.data.melds[0].type,'addedKong','四副状态的碰仍能升级加杠');
  pick(B);await settle();
  equal(page.data.result.mode,'advice','四副副露补张后仍可建议最后门前牌');
  page.onChooseDiscard(event({source:'draw'}));page.onConfirmDiscard();await settle();
  equal(page.data.hand.length,1,'四副副露补张出牌后只保留门前一张');

  const mingKongHand=[E,E,E,0,1,2,9,10,11,18,19,20,4];
  await load(mingKongHand);
  ok(findCall('mingKong',E),'三张东且外部第四张可用时提供明杠');
  page.onQuickMeld(event({action:'mingKong',code:E}));await settle();
  equal(page.data.melds[0].type,'mingKong','明杠副露类型正确');
  equal(Array.from(page.data.melds[0].codes),[E,E,E,E],'明杠副露记录四张');
  equal(page.data.hand.length,10,'明杠后门前基准张数正确');
  equal(page.data.awaitingSupplement,true,'明杠后等待补张');
  equal(page.data.callOptions.length,0,'明杠补张前隐藏碰杠选项');
  pick(B);await settle();
  equal(page.data.result.mode,'advice','明杠补张后可比较出牌');
  page.onChooseDiscard(event({source:'draw'}));page.onConfirmDiscard();await settle();
  equal(page.data.hand.length,10,'明杠补张出牌后保持门前基准张数');

  const anKongHand=[E,E,E,E,0,1,2,9,10,11,18,19,20];
  await load(anKongHand);
  equal(findCall('anKong',E),undefined,'暗杠须在摸牌回合而非13张静态手牌中执行');
  pick(N);await settle();
  ok(findCall('anKong',E),'持四张东且另有正常摸牌时提供暗杠');
  page.onQuickMeld(event({action:'anKong',code:E}));await settle();
  equal(page.data.melds[0].type,'anKong','暗杠副露类型正确');
  equal(Array.from(page.data.melds[0].codes),[E,E,E,E],'暗杠副露记录四张');
  equal(codes().length,10,'暗杠保留原本正常摸牌并转换四张手牌');
  ok(codes().includes(N),'暗杠后未丢失原摸牌');
  equal(page.data.drawnTile,null,'暗杠后等待补张，不把原摸牌留在槽中');
  equal(page.data.awaitingSupplement,true,'暗杠后进入补张阶段');
  pick(B);await settle();
  equal(page.data.result.mode,'advice','暗杠补张后进入出牌建议');
  page.onChooseDiscard(event({source:'draw'}));page.onConfirmDiscard();await settle();
  equal(page.data.hand.length,10,'暗杠补张出牌后保持门前基准张数');
  page.onClear();await settle();

  // Exercise the new recommendation fields through the actual Page mapping.
  await load(screenshotAdviceHand.slice(0,13));
  pick(3);await settle();
  equal(page.data.result.items[0].key,2,'页面首推截图手牌打3万');
  equal([page.data.result.items[0].pointPotential,page.data.result.items[0].dianpaoPointPotential,page.data.result.items[0].highestWaitPoint],[94,34,10],'页面正确传递听口点值指标');
  await load(reportPriorityHand.slice(0,13));
  page.setData({discards:[23,23].map((code,i)=>Object.assign({uid:13000+i},algo.tileInfo(code)))});
  pick(23);await settle();
  equal(page.data.result.mode,'advice','已弃两张6筒再摸6筒时进入实际出牌建议');
  equal(page.data.result.items[0].key,18,'页面首推可报听的打1筒，不被低点听口较高权重覆盖');
  equal(page.data.result.items[0].canBaoTing,true,'页面首推保留实际可用高点报听口');
  equal(page.data.selectedDiscard.code,18,'页面默认待打牌与可报听首推一致');
  equal(page.data.result.items.find(item=>item.key===23).canBaoTing,false,'仍完整展示不能报听的打6筒候选');
  page.onClear();await settle();
  const deadBase=deadTenpaiHand.slice(0,-1).map((code,i)=>Object.assign({uid:10000+i},algo.tileInfo(code)));
  const visibleDiscardTiles=[23,23,23,23,26,26,26,26].map((code,i)=>Object.assign({uid:11000+i},algo.tileInfo(code)));
  page.setData({hand:deadBase,drawnTile:Object.assign({uid:12000},algo.tileInfo(B)),discards:visibleDiscardTiles});
  page.computeResult();await settle();
  equal(page.data.result.mode,'advice','死听页面场景进入出牌建议');
  equal(page.data.result.items.find(item=>item.key===B).deadTenpai,true,'页面保留死听状态供模板提示');
  page.onClear();await settle();

  // No draw -> wait, not advice; draw -> compare all 14, including tsumogiri.
  const callsBefore=adviceCalls.length;
  await load(adviceHand);
  equal(page.data.result.mode,'waiting','13张不听时等待摸牌');
  equal(adviceCalls.length,callsBefore,'没有摸牌绝不调用建议');
  const originalCodes=codes(),originalUids=Array.from(page.data.hand,t=>t.uid);
  pick(N);await settle();
  equal(page.data.result.mode,'advice','摸牌后才分析14张出牌');
  equal(adviceCalls[adviceCalls.length-1].length,14,'实际传入生产算法14张');
  equal(count(adviceCalls[adviceCalls.length-1]),count(adviceHand.concat(N)),'分析确实包含摸到的牌');
  equal(page.data.result.items.find(r=>r.key===N).isDrawn,true,'摸牌候选标为可摸切');
  ok(page.data.selectedDiscard,'默认选中推荐出牌');
  const drawUid=page.data.drawnTile.uid;
  page.onChooseDiscard(event({code:9}));
  equal(page.data.hand.length,13,'选牌只是高亮尚未打出');
  const selectedUid=page.data.selectedDiscard.uid;
  page.onConfirmDiscard();await settle();
  equal(page.data.hand.length,13,'打出原手牌后仍为13张');
  equal(page.data.drawnTile,null,'确认后清空摸牌槽');
  equal(page.data.lastDiscard.code,9,'记录实际打出的1条');
  ok(!page.data.hand.some(t=>t.uid===selectedUid),'只删掉所选实体牌');
  ok(page.data.hand.some(t=>t.uid===drawUid),'新摸北加入剩余手牌');
  equal(page.data.result.mode,'ting','打出后根据新13张重算听口');
  equal(page.data.undoAvailable,true,'支持撤销刚才一次出牌');
  page.onUndoDiscard();await settle();
  equal(codes(),originalCodes,'撤销恢复原13张');
  equal(Array.from(page.data.hand,t=>t.uid),originalUids,'撤销恢复原实体身份');
  equal(page.data.drawnTile.uid,drawUid,'撤销恢复独立摸牌');
  equal(page.data.undoAvailable,false,'撤销不会重复累加牌');
  page.onChooseDiscard(event({source:'draw'}));
  page.onConfirmDiscard();await settle();
  equal(codes(),originalCodes,'摸切保留原手牌13张');
  equal(page.data.drawnTile,null,'摸切后等待下次摸牌');
  pick(B);await settle();
  equal(page.data.undoAvailable,false,'进入新摸牌后旧撤销失效，避免吞掉新摸牌');
  const secondDrawUid=page.data.drawnTile.uid;
  page.onUndoDiscard();
  equal(page.data.drawnTile.uid,secondDrawUid,'无效旧撤销不覆盖本次摸牌');
  // Rapid replacement/clear must cancel results belonging to the previous draw.
  pick(S);pick(W);await settle();
  equal(page.data.drawnTile.code,W,'连续换摸牌保留最后一张');
  equal(count(adviceCalls[adviceCalls.length-1]),count(adviceHand.concat(W)),'新建议不使用旧摸牌');
  pick(S);page.onClearDraw();await settle();
  equal(page.data.drawnTile,null,'清除摸牌不被旧计算覆盖');
  equal(page.data.result.mode,'waiting','清除后恢复13张状态');

  // The same tile code can represent different physical hand/draw instances.
  await load(screenshotHand);
  pick(4);await settle();
  page.onChooseDiscard(event({code:4}));
  equal(page.data.selectedDiscard.fromDraw,true,'同牌码建议优先选摸牌，方便摸切');
  const sameCodeHandIndex=page.data.hand.findIndex(t=>t.code===4);
  const sameCodeHandUid=page.data.hand[sameCodeHandIndex].uid;
  const sameCodeDrawUid=page.data.drawnTile.uid;
  page.onHandTap(event({index:sameCodeHandIndex}));
  equal(page.data.selectedDiscard.uid,sameCodeHandUid,'点具体手牌能覆盖同码摸切选择');
  equal(page.data.selectedDiscard.fromDraw,false,'具体手牌身份正确');
  page.onConfirmDiscard();await settle();
  equal(page.data.hand.filter(t=>t.code===4).length,1,'重复牌出牌只移除一张');
  ok(page.data.hand.some(t=>t.uid===sameCodeDrawUid),'同码摸牌在弃原手牌后加入手牌');
  page.onUndoDiscard();await settle();
  page.onClearDraw();await settle();
  page.onHandTap(event({index:0}));
  equal(page.data.hand.length,12,'没有摸牌时点手牌可修正录入');
  equal(page.data.result,null,'未满13张清空旧结果');
  equal(page.data.undoAvailable,false,'修改初始手牌清空撤销');

  // Fourth tile comes in; replacing that same draw must be a legal no-op.
  const threeEast=[E,E,E,0,1,2,9,10,11,18,19,20,4];
  await load(threeEast);pick(E);await settle();
  const fourthUid=page.data.drawnTile.uid;
  pick(E);
  equal(page.data.drawnTile.uid,fourthUid,'手牌3张+摸1张再点同牌不误拒或新增');
  equal(page.data.groups.find(g=>g.label==='风').tiles.find(t=>t.code===E).disabled,false,'旧摸牌替换时不累计第五张');
  const fourEast=[E,E,E,E,0,1,2,9,10,11,18,19,20];
  await load(fourEast);pick(E);
  equal(page.data.drawnTile,null,'原手已有4张时禁止第5张摸牌');
  pick(N);await settle();pick(E);
  equal(page.data.drawnTile.code,N,'非法替换不丢失已有摸牌');
  equal(page.data.hand.length,13,'所有状态手牌上限13');
  ok(adviceCalls.every(tiles=>tiles.length===14),'所有实际页面建议调用均为14张');
  page.onClear();
  adviceHand.forEach(pick);pick(N);page.onClear();await settle();
  equal(page.data.result,null,'清空取消异步14张建议');
  equal(page.data.drawnTile,null,'清空同时清摸牌槽');
  equal(page.data.hand.length,0,'清空同时清手牌');

  // All four physical copies remain seen after one East leaves the hand. A
  // discarded East cannot be offered as a fifth draw or replace a valid draw.
  await load(fourEast);
  checkHistory([],'新局');
  pick(N);await settle();
  const quotaEast=page.data.hand.find(tile=>tile.code===E);
  page.onChooseDiscard(event({uid:quotaEast.uid}));
  equal(historyCodes(),[],'仅选择要出的东风不记录弃牌');
  page.onConfirmDiscard();await settle();
  checkHistory([E],'四东打出一张后');
  equal(discards()[0],{uid:quotaEast.uid,code:E,name:'东'},'手切记录实际东风实体');
  equal(codes().filter(code=>code===E).length,3,'出一东后手牌剩三东');
  equal(pickerTile(E).selectedCount,3,'选牌数量仅显示当前三东手牌');
  equal(pickerTile(E).discardedCount,1,'选牌器另列已弃的一东');
  equal(pickerTile(E).disabled,true,'三东手牌加一东弃牌耗尽四张');
  const quotaHand=Array.from(page.data.hand,t=>t.uid),quotaToasts=toasts.length;
  pick(E);await settle();
  equal(page.data.drawnTile,null,'四东已见时不能再摸第五东');
  equal(Array.from(page.data.hand,t=>t.uid),quotaHand,'非法第五东不改变手牌实体');
  ok(toasts.length>quotaToasts,'第五张已见牌显示提示');
  pick(B);await settle();
  const validDrawUid=page.data.drawnTile.uid;
  pick(E);await settle();
  equal(page.data.drawnTile.uid,validDrawUid,'考虑弃牌的非法替换保留现有白板摸牌');
  checkHistory([E],'拒绝非法替换后');
  page.onClearDraw();await settle();
  // Exercise the calculation boundary independently of onPick: the 14 tiles
  // alone are valid, but adding the discarded East makes a fifth physical copy.
  page.setData({drawnTile:Object.assign({uid:-1},algo.tileInfo(E))});
  page.computeResult();await settle();
  equal(page.data.result,null,'计算入口拒绝手牌加摸牌加弃牌的第五东，不误报自摸');
  ok(page.data.errorMessage,'非法真实来牌给出验证错误');
  checkHistory([E],'非法来牌校验后');
  page.onClearDraw();await settle();

  // Three complete numeric sequences, an East triplet and a singleton 8万:
  // the sole structural wait is 8万. Three real draws discarded in succession
  // reduce its remaining copies from three to zero without deleting the wait.
  await load(low);
  equal(Array.from(page.data.result.waits,wait=>wait.code),[4],'低点单骑明确只听5万');
  equal(page.data.result.canBaoTing,false,'只有5万听口时不能报听');
  const lowOnlyMessage=page.data.result.message;
  ok(/(?:≤\s*5|1[—–-]5|5点及以下)/.test(lowOnlyMessage),'低点口文案说明5点门槛');
  await load(high);
  equal(Array.from(page.data.result.waits,wait=>wait.code),[7],'高点单骑明确只听8万');
  equal(page.data.result.waits[0].remaining,3,'未出8万时还剩三张');
  equal(page.data.result.canBaoTing,true,'存在未见完的8万口可报听');
  const highHandUids=Array.from(page.data.hand,t=>t.uid),eightDiscards=[];
  for(let round=0;round<3;round++) {
    pick(7);await settle();
    equal(page.data.result.mode,'win','尚有实体8万时真实摸牌可以成牌 '+round);
    const drawn=page.data.drawnTile;
    if(round===2) {
      const sameDrawResult=page.data.result,sameDrawToasts=toasts.length;
      pick(7);await settle();
      equal(page.data.drawnTile.uid,drawn.uid,'手牌加历史三张时重选第四张摸牌是实体no-op');
      equal(page.data.result===sameDrawResult,true,'同码重选不清除当前已算结果');
      equal(toasts.length,sameDrawToasts,'同码重选不误报第五张');
      equal(pickerTile(7).selectedCount,2,'数量只含手牌一张和当前摸牌一张');
      equal(pickerTile(7).discardedCount,2,'同码重选不改变此前两张弃牌');
      equal(pickerTile(7).disabled,false,'禁用判断不累计将被替换的旧摸牌');
    }
    page.onChooseDiscard(event({source:'draw'}));
    equal(historyCodes(),Array(round).fill(7),'选中摸切不提前累计 '+round);
    page.onConfirmDiscard();await settle();
    eightDiscards.push({uid:drawn.uid,code:7,name:'8万'});
    equal(discards(),eightDiscards,'连续同码摸切保留各自实体和先后次序 '+round);
    checkHistory(Array(round+1).fill(7),'第'+(round+1)+'次摸切8万');
    equal(Array.from(page.data.hand,t=>t.uid),highHandUids,'摸切不替换初始手牌实体 '+round);
    equal(page.data.result.mode,'ting','摸切后仍展示13张结构听口 '+round);
    equal(Array.from(page.data.result.waits,wait=>wait.code),[7],'见完前后不丢失结构8万口 '+round);
    equal(page.data.result.waits[0].remaining,2-round,'13张听口扣除累计已弃8万 '+round);
    equal(page.data.result.totalRemaining,2-round,'13张总剩张随历史递减 '+round);
    equal(page.data.result.canBaoTing,round<2,'报听必须有剩余的高点听口 '+round);
    equal(pickerTile(7).selectedCount,1,'选牌数量不混入弃牌 '+round);
    equal(pickerTile(7).discardedCount,round+1,'选牌器显示累计同码弃牌 '+round);
  }
  equal(page.data.result.waits[0].baoTingEligible,true,'8万结构听口仍满足点数门槛');
  ok(/(?:已见完|没有剩余|无剩余|剩余.*0|耗尽)/.test(page.data.result.message),'高点口见完文案解释无剩余');
  ok(page.data.result.message!==lowOnlyMessage,'高点已见完与全部低点听口采用不同提示');
  equal(pickerTile(7).disabled,true,'一张8万手牌加三张已弃时禁再摸');
  pick(7);await settle();
  equal(page.data.drawnTile,null,'零剩张的高点结构听口不可再录成真实来牌');
  equal(algo.canWin(high.concat(7)),true,'实体校验场景本身确有8万成牌结构');
  page.setData({drawnTile:Object.assign({uid:-2},algo.tileInfo(7))});
  page.computeResult();await settle();
  equal(page.data.result,null,'即便能拼成胡牌，已见完的8万也不能作为真实来牌');
  ok(page.data.errorMessage,'结构可胡但实体不存在时显示验证错误');
  checkHistory([7,7,7],'拒绝死口真实摸牌后');

  // 12345万 + 123条 + 东东东 + 11筒 waits on 3万/6万. Exhaust
  // only 6万: a live low-point wait must not revive the dead high-point wait's
  // bao-ting eligibility or trigger the misleading all-low-points message.
  const mixedPointHand=[0,1,2,3,4,9,10,11,E,E,E,18,18];
  await load(mixedPointHand);
  equal(algo.findTing(mixedPointHand),[2,5],'明确构造的两面听口是3万和6万');
  for(let round=0;round<4;round++) {
    pick(5);await settle();
    page.onChooseDiscard(event({source:'draw'}));
    page.onConfirmDiscard();await settle();
  }
  equal(Array.from(page.data.result.waits,wait=>[wait.code,wait.remaining]),[[2,3],[5,0]],'保留活的3万口及见完的6万结构口');
  equal(page.data.result.totalRemaining,3,'高点见完时总剩张仍含活的低点口');
  equal(page.data.result.canBaoTing,false,'活低点口和死高点口不能合并成可报听');
  ok(/(?:已见完|没有剩余|无剩余|剩余.*0|耗尽)/.test(page.data.result.message),'仍有低点活口时也明确提示高点口已见完');
  ok(page.data.result.message!==lowOnlyMessage,'高点见完分支不误称全部听口均低于门槛');
  checkHistory([5,5,5,5],'高点两面口耗尽');

  // Maintain an ordered river over several rounds and prove the page passes its
  // cumulative histogram into the production recommendation, not only the last
  // discard. With 1条 discarded from this hand + 北, the only waits are 南/西.
  await load(adviceHand);
  const riverHandUids=Array.from(page.data.hand,t=>t.uid),river=[];
  for(const code of [N,S,N]) {
    const before=discards();
    pick(code);await settle();
    equal(page.data.result.mode,'advice','连续摸牌仍比较完整14张');
    equal(adviceOptionsCalls[adviceOptionsCalls.length-1],{visibleCounts:count(river.map(tile=>tile.code))},'每轮建议收到此前全部弃牌计数');
    const currentDraw=page.data.drawnTile;
    page.onChooseDiscard(event({code:9}));
    equal(discards(),before,'改选原手牌只是高亮');
    page.onChooseDiscard(event({source:'draw'}));
    equal(discards(),before,'再次改选摸切仍不记牌');
    if(code===N&&river.length===2) {
      const row=page.data.result.items.find(item=>item.key===9);
      equal(Array.from(row.tingWaits,wait=>[wait.code,wait.remaining]),[[S,3],[W,4]],'累计南风弃牌使1条候选只余南3西4');
      equal(row.remainingCount,7,'生产建议的总进张扣除历史南风');
    }
    page.onConfirmDiscard();await settle();
    river.push({uid:currentDraw.uid,code,name:algo.nameOf(code)});
    equal(discards(),river,'跨轮摸切按时间顺序追加实际实体');
    equal(Array.from(page.data.hand,t=>t.uid),riverHandUids,'跨轮摸切保留手牌实体');
    checkHistory(river.map(tile=>tile.code),'连续摸切历史');
    page.onConfirmDiscard();await settle();
    equal(discards(),river,'同轮重复确认不重复记录弃牌');
  }
  equal(historyCodes(),[N,S,N],'弃牌河不按牌码排序也不合并重复北风');
  equal(pickerTile(N).selectedCount,0,'弃过北风不增加当前选择数量');
  equal(pickerTile(N).discardedCount,2,'重复北风独立累计成两张');

  // Undo restores the exact pre-discard river and physical hand/draw, removing
  // only the latest confirmed tile rather than clearing earlier rounds.
  pick(B);await settle();
  equal(adviceOptionsCalls[adviceOptionsCalls.length-1],{visibleCounts:count([N,S,N])},'后续建议收到北2南1，而非上一张北1');
  equal(count(adviceCalls[adviceCalls.length-1]),count(adviceHand.concat(B)),'观测options不改变原adviceCalls数组契约');
  const beforeUndoRiver=discards(),beforeUndoHand=Array.from(page.data.hand,t=>t.uid);
  const beforeUndoDraw=page.data.drawnTile.uid;
  const handDiscard=page.data.hand.find(tile=>tile.code===9);
  page.onChooseDiscard(event({uid:handDiscard.uid}));
  page.onConfirmDiscard();await settle();
  checkHistory([N,S,N,9],'已有三张历史后手切');
  equal(discards()[3],{uid:handDiscard.uid,code:9,name:'1条'},'手切追加被移除的原手牌实体');
  ok(page.data.hand.some(tile=>tile.uid===beforeUndoDraw),'手切时白板摸牌并入手牌');
  page.onUndoDiscard();await settle();
  equal(discards(),beforeUndoRiver,'撤销只移除最后一张并恢复全部先前历史实体');
  checkHistory([N,S,N],'撤销最后一次手切');
  equal(Array.from(page.data.hand,t=>t.uid),beforeUndoHand,'撤销恢复原手牌顺序及实体');
  equal(page.data.drawnTile.uid,beforeUndoDraw,'撤销恢复当次摸牌实体');
  equal(page.data.selectedDiscard.uid,handDiscard.uid,'撤销恢复原出牌选择');
  equal(page.data.lastDiscard.uid,river[2].uid,'撤销恢复前一轮最后弃牌');
  equal(page.data.undoAvailable,false,'一个快照只允许撤销一次');
  page.onUndoDiscard();await settle();
  equal(discards(),beforeUndoRiver,'重复撤销不能继续删早先历史');
  equal(page.data.drawnTile.uid,beforeUndoDraw,'重复撤销不更换摸牌');

  // Correction and draw replacement preserve the river, while invalidating the
  // prior discard snapshot. Clearing the round is the only river reset.
  page.onClearDraw();await settle();
  equal(discards(),beforeUndoRiver,'清除本次白板摸牌保留已有弃牌历史');
  equal(page.data.undoAvailable,false,'清除摸牌后旧撤销不可用');
  page.onUndoDiscard();
  equal(page.data.drawnTile,null,'清除后旧撤销不会复活白板摸牌');
  pick(B);await settle();
  page.onChooseDiscard(event({source:'draw'}));
  const correctionDraw=page.data.drawnTile;
  page.onConfirmDiscard();await settle();
  river.push({uid:correctionDraw.uid,code:B,name:'白'});
  equal(page.data.undoAvailable,true,'修正前确有可用的上一轮撤销');
  const correctionIndex=page.data.hand.findIndex(tile=>tile.code===9);
  page.onHandTap(event({index:correctionIndex}));await settle();
  equal(page.data.hand.length,12,'无摸牌时手动删除只修正初始手牌');
  equal(discards(),river,'手动修正初始手牌不抹掉历史');
  checkHistory([N,S,N,B],'修正初始手牌后');
  equal(page.data.undoAvailable,false,'手动修正使先前确实存在的撤销失效');
  equal(page.data.result,null,'手牌不足13张时移除旧分析');
  page.onUndoDiscard();await settle();
  equal(page.data.hand.length,12,'失效撤销不覆盖手动修正');
  equal(discards(),river,'失效撤销也不移除历史白板');
  pick(9);await settle();
  equal(count(codes()),count(adviceHand),'重新补足手牌完成修正');
  equal(discards(),river,'补录初始手牌仍保留历史');

  const callsBeforeRapid=adviceCalls.length;
  pick(W);pick(C);pick(F);await settle();
  equal(page.data.drawnTile.code,F,'有历史时快速换摸牌仍只保留最后的发');
  equal(adviceCalls.length,callsBeforeRapid+1,'快速替换取消前两次未完成建议');
  equal(count(adviceCalls[adviceCalls.length-1]),count(adviceHand.concat(F)),'最新建议不含先前西风或红中');
  equal(adviceOptionsCalls[adviceOptionsCalls.length-1],{visibleCounts:count([N,S,N,B])},'快速替换仍传入完整历史');
  equal(discards(),river,'换摸牌不把被替换的摸牌记作弃牌');
  equal(pickerTile(F).selectedCount,1,'选牌数量含当前发摸牌');
  equal(pickerTile(W).selectedCount,0,'选牌数量不保留被替换的西摸牌');
  const callsBeforeDrawClear=adviceCalls.length;
  pick(W);page.onClearDraw();await settle();
  equal(adviceCalls.length,callsBeforeDrawClear,'清除摸牌取消其未完成建议');
  equal(page.data.drawnTile,null,'快速换牌后清除不复活摸牌');
  equal(page.data.result.mode,'waiting','快速清除后恢复13张未听状态');
  equal(discards(),river,'快速清除摸牌仍保留完整历史');
  equal(page.data.undoAvailable,false,'换牌及清除后旧撤销无效');
  pick(W);page.onClear();await settle();
  checkHistory([],'显式清空本局');
  equal(page.data.hand.length,0,'清空本局重置手牌');
  equal(page.data.drawnTile,null,'清空本局重置摸牌');
  equal(page.data.selectedDiscard,null,'清空本局重置待确认选择');
  equal(page.data.lastDiscard,null,'清空本局重置上一张弃牌');
  equal(page.data.undoAvailable,false,'清空本局重置撤销状态');
  equal(page.data.result,null,'有历史时清空仍阻止旧异步结果返回');
  equal(page.data.calculating,false,'清空后结束计算状态');
  ok(page.data.groups.every(group=>group.tiles.every(tile=>tile.selectedCount===0&&tile.discardedCount===0&&!tile.disabled)),'清空同步重置所有选牌器计数和禁用状态');
  page.onUnload();
}
pageChecks().then(()=>{
  console.timeEnd('regression');
  console.log(`PASS: ${assertions} assertions; ${honorHands} honor win states; ${honorTingHands} honor wait states; ${multiChecks} full-honor decomposition counts; ${honorCaptureChecks} honor arrival-role checks; full draw/discard/undo flow.`);
}).catch(error=>{console.error(error);process.exitCode=1;});
