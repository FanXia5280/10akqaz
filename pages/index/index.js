const mahjong = require('../../utils/mahjong');

const GROUP_RANGES = [
  { label: '万', from: 0, to: 9 },
  { label: '条', from: 9, to: 18 },
  { label: '筒', from: 18, to: 27 },
  { label: '风', from: 27, to: 31 },
  { label: '字', from: 31, to: 34 }
];

function tileCounts(tiles) {
  const counts = new Array(34).fill(0);
  // 页面状态使用带code的实体牌；纯算法校验路径也会传入牌码数组。
  tiles.forEach(tile => counts[typeof tile === 'number' ? tile : tile.code]++);
  return counts;
}

function meldTiles(melds = []) {
  return melds.flatMap(meld => meld.codes.map(code => ({ code })));
}

function visibleTiles(discards = [], melds = []) {
  return discards.concat(meldTiles(melds));
}

function pickerGroups(hand, drawnTile, discards = [], melds = []) {
  const handCounts = tileCounts(hand);
  const discardedCounts = tileCounts(discards);
  const exposedCounts = tileCounts(meldTiles(melds));
  return GROUP_RANGES.map(group => ({
    label: group.label,
    tiles: Array.from({ length: group.to - group.from }, (_, i) => {
      const code = group.from + i;
      const knownCount = handCounts[code] + discardedCounts[code] + exposedCounts[code];
      return Object.assign({}, mahjong.tileInfo(code), {
        selectedCount: handCounts[code] + (drawnTile && drawnTile.code === code ? 1 : 0),
        discardedCount: discardedCounts[code],
        exposedCount: exposedCounts[code],
        // 已有摸牌时点选会替换它；弃牌和副露始终占用实际四张上限。
        disabled: knownCount >= 4
      });
    })
  }));
}

function sortHand(hand) {
  return hand.slice().sort((a, b) => a.code - b.code || a.uid - b.uid);
}

function copyTile(tile) {
  return tile ? Object.assign({}, tile) : null;
}

// 选择实际那一张牌；建议按牌码点选时，同码优先摸切。
// 显式uid用于从手牌里精确选一张，即使摸牌与它同码也不代选。
function discardSelection(hand, drawnTile, request) {
  let tile = null;
  let fromDraw = false;
  if (request.source === 'draw') {
    tile = drawnTile;
    fromDraw = !!drawnTile;
  } else if (request.uid !== undefined && request.uid !== null && request.uid !== '') {
    const uid = Number(request.uid);
    if (!Number.isInteger(uid)) return null;
    if (drawnTile && drawnTile.uid === uid) {
      tile = drawnTile;
      fromDraw = true;
    } else tile = hand.find(item => item.uid === uid);
  } else if (request.code !== undefined && request.code !== null && request.code !== '') {
    const code = Number(request.code);
    if (!Number.isInteger(code) || code < 0 || code > 33) return null;
    if (drawnTile && drawnTile.code === code) {
      tile = drawnTile;
      fromDraw = true;
    } else tile = hand.find(item => item.code === code);
  }
  return tile ? { uid: tile.uid, code: tile.code, name: tile.name, fromDraw } : null;
}

function displayPatterns(patterns) {
  return patterns.map(pattern => {
    const use = pattern.winningUse;
    return {
      id: pattern.id,
      kind: pattern.kind,
      label: pattern.label,
      quadCount: pattern.quadCount,
      detail: pattern.detail,
      winUseText: pattern.winUseText || '',
      groups: pattern.groups.map((group, gi) => ({
        key: String(gi),
        tiles: group.map((code, ti) => ({
          code, key: gi + '-' + ti,
          isWinning: !!use && use.groupIndex === gi && use.tileIndex === ti
        }))
      })),
      pair: pattern.pair && pattern.pair.map((code, i) => ({
        code, key: 'p-' + i,
        isWinning: !!use && use.groupIndex === -1 && use.tileIndex === i
      }))
    };
  });
}

function displayWait(wait) {
  return Object.assign({}, mahjong.tileInfo(wait.code), {
    remaining: wait.remaining,
    baoTingEligible: wait.baoTingEligible,
    canDianpao: wait.canDianpao,
    canZimo: wait.canZimo,
    methodsText: wait.remaining === 0 ? '已见完' : wait.canDianpao ? '可点炮 · 可自摸' : '只能自摸',
    methodReason: wait.methodReason,
    patternSummary: [...new Set(wait.patterns.map(pattern => pattern.label))].join(' / '),
    patterns: displayPatterns(wait.patterns),
    patternCount: wait.patterns.length,
    expanded: false
  });
}

function tingResult(waits, openMeldCount = 0) {
  const canBaoTing = waits.some(wait => wait.remaining > 0 && wait.baoTingEligible);
  const hasHighWait = waits.some(wait => wait.baoTingEligible);
  const totalRemaining = waits.reduce((sum, wait) => sum + wait.remaining, 0);
  const handCount = 13 - 3 * openMeldCount;
  const prefix = openMeldCount ? `已有${openMeldCount}副碰杠、门前${handCount}张` : '当前13张';
  const baoTingText = canBaoTing ? '✓ 可以报听（扣牌）'
    : totalRemaining === 0 ? '不能报听 · 听口均已见完'
      : hasHighWait ? '不能报听 · 大于5点听口已见完' : '不能报听 · 听口全部 ≤5 点';
  return {
    mode: 'ting',
    canBaoTing,
    baoTingText,
    totalWaitKinds: waits.length,
    totalRemaining,
    message: canBaoTing
      ? `${prefix}已听牌，字牌来牌能作将、刻子或七对子时可接炮，只补三风/中发白组时须自摸。`
      : totalRemaining === 0
        ? `${prefix}有成牌结构，但听口均已见完，暂无可用听口，不能报听。`
        : hasHighWait
          ? `${prefix}的大于5点听口已见完，剩余可用听口全部≤5点，按当前规则不能报听。请选择本次摸牌后继续分析。`
          : `${prefix}有成牌听口，但全部≤5点，按当前规则不能报听。请选择本次摸牌后继续分析。`,
    waits: waits.map(displayWait)
  };
}

function adviceResult(codes14, drawnTile, visibleCounts, openMeldCount = 0, callNeedsDiscard = false) {
  const handCount = 13 - 3 * openMeldCount;
  const message = callNeedsDiscard
    ? `碰牌后门前有${codes14.length}张，请先选择一张打出；建议已按${openMeldCount}副碰杠计算。剩余牌数扣除门前牌、本局弃牌和副露。`
    : `按${handCount}张门前手牌＋本次摸牌共${codes14.length}张比较打出一张后的结果。剩余张数已扣门前牌、本局弃牌和副露，未录入他家牌河。`;
  const suggestOptions = { visibleCounts };
  if (openMeldCount) suggestOptions.openMeldCount = openMeldCount;
  return {
    mode: 'advice',
    isFourteen: true,
    message,
    items: mahjong.suggestDiscard(codes14, suggestOptions).map((item, i) => ({
      key: item.tile,
      tile: mahjong.tileInfo(item.tile),
      shanten: item.shanten,
      waitsCount: item.waits.length,
      remainingCount: item.remainingCount,
      pointPotential: item.pointPotential,
      dianpaoPointPotential: item.dianpaoPointPotential,
      highestWaitPoint: item.highestWaitPoint,
      waits: item.waits.map(code => mahjong.tileInfo(code)),
      best: i === 0,
      tingWaits: item.tingWaits.map(wait => Object.assign({}, mahjong.tileInfo(wait.code), {
        remaining: wait.remaining,
        baoTingEligible: wait.baoTingEligible,
        canDianpao: wait.canDianpao,
        canZimo: wait.canZimo,
        methodsText: wait.remaining === 0 ? '已见完' : wait.canDianpao ? '可点炮 · 可自摸' : '只能自摸',
        methodReason: wait.methodReason
      })),
      canBaoTing: item.canBaoTing,
      deadTenpai: item.deadTenpai,
      isDrawn: !!drawnTile && drawnTile.code === item.tile
    }))
  };
}

function removeCopies(hand, code, amount) {
  let removed = 0;
  const rest = [];
  hand.forEach(tile => {
    if (tile.code === code && removed < amount) removed++;
    else rest.push(tile);
  });
  return removed === amount ? rest : null;
}

function callOptionsResult(hand, melds, visibleCounts, drawnTile, awaitingSupplement = false) {
  const openMeldCount = melds.length;
  const baseCount = 13 - 3 * openMeldCount;
  const options = [];
  if (awaitingSupplement || hand.length !== baseCount) return options;
  const counts = tileCounts(hand);
  const codes = hand.map(tile => tile.code);
  const beforeShanten = mahjong.shantenOf(drawnTile ? codes.concat([drawnTile.code]) : codes, openMeldCount);
  const addOption = (action, code, removeCount, exposedCount, label, afterShanten, bestDiscard) => {
    const recommendation = action === 'peng'
      ? !!bestDiscard && bestDiscard.shanten < beforeShanten
      : action === 'mingKong' && afterShanten < beforeShanten;
    const recommendationText = action === 'peng'
      ? (recommendation ? '建议碰' : '暂不建议碰')
      : action === 'mingKong'
        ? (recommendation ? '建议明杠' : '可明杠')
        : '可暗杠';
    options.push({
      key: action + '-' + code,
      action,
      code,
      name: mahjong.nameOf(code),
      label,
      removeCount,
      meldTileCount: exposedCount,
      recommendation,
      recommendationText,
      beforeShanten,
      afterShanten: bestDiscard ? bestDiscard.shanten : afterShanten,
      discardName: bestDiscard ? mahjong.nameOf(bestDiscard.tile) : '',
      reason: action === 'peng'
        ? bestDiscard
          ? `碰后打${mahjong.nameOf(bestDiscard.tile)} · 距听${bestDiscard.shanten}步（原${beforeShanten}步）`
          : '碰后无可用进张，不建议碰'
        : action === 'anKong'
          ? '暗杠后需补张，再确认打出'
          : action === 'mingKong'
            ? `杠后补张 · 门前距听约${afterShanten}步`
            : '加杠后需选补张'
    });
  };

  if (drawnTile) {
    // 已碰牌摸到第四张，可加杠；暗杠须有四张在手并处于摸牌回合。
    const peng = melds.find(meld => meld.type === 'peng' && meld.code === drawnTile.code);
    if (peng) options.push({
      key: 'addedKong-' + drawnTile.code,
      action: 'addedKong',
      code: drawnTile.code,
      name: mahjong.nameOf(drawnTile.code),
      label: '加杠',
      meldId: peng.id,
      recommendation: false,
      recommendationText: '可加杠',
      reason: '加杠后需选补张'
    });
    if (openMeldCount < 4) {
      for (let code = 0; code < 34; code++) {
        if (counts[code] !== 4 || counts[code] + visibleCounts[code] > 4) continue;
        const after = removeCopies(hand, code, 4);
        const afterCodes = after.map(tile => tile.code).concat([drawnTile.code]);
        addOption('anKong', code, 4, 4, '暗杠',
          mahjong.shantenOf(afterCodes, openMeldCount + 1), null);
      }
    }
    return options;
  }

  if (openMeldCount >= 4) return options;
  const addOpenMeldOption = (action, code, removeCount, exposedCount, label, afterShanten, bestDiscard) => {
    addOption(action, code, removeCount, exposedCount, label, afterShanten, bestDiscard);
  };
  for (let code = 0; code < 34; code++) {
    const held = counts[code];
    if (held >= 2 && held + visibleCounts[code] + 1 <= 4) {
      const after = removeCopies(hand, code, 2);
      const known = visibleCounts.slice();
      known[code] += 3;
      const plan = mahjong.suggestDiscard(after.map(tile => tile.code), {
        visibleCounts: known, openMeldCount: openMeldCount + 1
      });
      addOpenMeldOption('peng', code, 2, 3, '碰', plan[0] ? plan[0].shanten : Infinity, plan[0]);
    }
    if (held >= 3 && held + visibleCounts[code] + 1 <= 4) {
      const after = removeCopies(hand, code, 3);
      const known = visibleCounts.slice();
      known[code] += 4;
      const nextShanten = mahjong.shantenOf(after.map(tile => tile.code), openMeldCount + 1);
      addOpenMeldOption('mingKong', code, 3, 4, '明杠', nextShanten, null);
    }
  }
  return options;
}

Page({
  _uid: 0,
  _meldUid: 0,
  _revision: 0,
  _pendingCompute: null,
  _undoSnapshot: null,

  data: {
    groups: pickerGroups([], null),
    hand: [],
    drawnTile: null,
    melds: [],
    callOptions: [],
    callNeedsDiscard: false,
    awaitingSupplement: false,
    discards: [],
    selectedDiscard: null,
    undoAvailable: false,
    lastDiscard: null,
    calculating: false,
    errorMessage: '',
    pickerModal: false,
    waitModal: null,
    advExpanded: null,
    result: null
  },

  onLoad() {
    // 自定义导航仍保留微信右上角菜单；显式展示好友转发和朋友圈入口。
    wx.showShareMenu({
      withShareTicket: false,
      menus: ['shareAppMessage', 'shareTimeline']
    });
  },

  onShareAppMessage() {
    // 固定回到空白初始页，不把当前手牌或弃牌状态写入分享链接。
    return {
      title: '永济扣点点麻将听牌器',
      path: '/pages/index/index',
      imageUrl: '/assets/share-cover.png'
    };
  },

  onShareTimeline() {
    return {
      title: '永济扣点点麻将听牌器｜摸牌出牌助手',
      query: '',
      imageUrl: '/assets/share-cover-timeline.png'
    };
  },

  _cancelCompute() {
    this._revision++;
    if (this._pendingCompute !== null) {
      clearTimeout(this._pendingCompute);
      this._pendingCompute = null;
    }
  },

  onUnload() {
    this._cancelCompute();
  },

  _baseHandCount() {
    return 13 - 3 * this.data.melds.length;
  },

  onPick(e) {
    const code = Number(e.currentTarget.dataset.code);
    if (!Number.isInteger(code) || code < 0 || code > 33) return;
    if (this.data.callNeedsDiscard) {
      wx.showToast({ title: '碰牌后请先确认打出一张', icon: 'none' });
      return;
    }
    const hand = this.data.hand;
    const baseCount = this._baseHandCount();
    const knownCounts = tileCounts(visibleTiles(this.data.discards, this.data.melds));
    const handCount = hand.filter(tile => tile.code === code).length;
    if (handCount + knownCounts[code] >= 4) {
      wx.showToast({ title: knownCounts[code] ? '手牌和已见牌已满4张' : '手牌已有同种牌4张', icon: 'none' });
      return;
    }
    this._undoSnapshot = null;
    if (hand.length < baseCount) {
      const tile = Object.assign({ uid: this._uid++ }, mahjong.tileInfo(code));
      this._applyHandState(sortHand(hand.concat([tile])), null, {
        awaitingSupplement: false,
        undoAvailable: false
      });
      return;
    }
    if (hand.length > baseCount) return;
    // 满足当前副露数的门前张数后，选入摸牌或杠后补张。
    if (this.data.drawnTile && this.data.drawnTile.code === code) return;
    const drawnTile = Object.assign({ uid: this._uid++ }, mahjong.tileInfo(code));
    this._applyHandState(hand, drawnTile, {
      awaitingSupplement: false,
      undoAvailable: false
    });
  },

  onSelectDraw() {
    const baseCount = this._baseHandCount();
    if (this.data.hand.length < baseCount) {
      wx.showToast({ title: '请先补齐当前门前手牌', icon: 'none' });
      return;
    }
    if (this.data.callNeedsDiscard) {
      wx.showToast({ title: '碰牌后请先确认打出一张', icon: 'none' });
      return;
    }
    // 门前牌已满：直接弹出全牌选择面板，免去往下滑动找牌。
    this.setData({ pickerModal: true });
  },

  onModalPick(e) {
    if (e.currentTarget.dataset && e.currentTarget.dataset.disabled) {
      wx.showToast({ title: '这种牌已满4张，选不了', icon: 'none' });
      return;
    }
    this.onPick(e);
    if (this.data.pickerModal) this.setData({ pickerModal: false });
  },

  onClosePickerModal() {
    if (this.data.pickerModal) this.setData({ pickerModal: false });
  },

  onOpenWaitModal(e) {
    if (!this.data.result || this.data.result.mode !== 'ting') return;
    const code = Number(e.currentTarget.dataset.code);
    if (!Number.isInteger(code) || code < 0 || code > 33) return;
    this.setData({ waitModal: code });
  },

  onCloseWaitModal() {
    if (this.data.waitModal !== null) this.setData({ waitModal: null });
  },

  onToggleAdvice(e) {
    const key = e.currentTarget.dataset.key;
    this.setData({ advExpanded: this.data.advExpanded === key ? null : key });
  },

  noop() {},

  onHandTap(e) {
    const index = Number(e.currentTarget.dataset.index);
    if (!Number.isInteger(index) || index < 0 || index >= this.data.hand.length) return;
    if (this.data.drawnTile || this.data.callNeedsDiscard) {
      const tile = this.data.hand[index];
      this.onChooseDiscard({ currentTarget: { dataset: { uid: tile.uid } } });
      return;
    }
    const hand = this.data.hand.slice();
    hand.splice(index, 1);
    this._undoSnapshot = null;
    this._applyHandState(hand, null, { undoAvailable: false });
  },

  onChooseDiscard(e) {
    if (!this.data.drawnTile && !this.data.callNeedsDiscard) return;
    const selected = discardSelection(this.data.hand, this.data.drawnTile, e.currentTarget.dataset || {});
    if (!selected) return;
    // 只选择，不先删牌；同次计算结束时会保留用户手动选择。
    this.setData({ selectedDiscard: selected });
  },

  onQuickMeld(e) {
    const action = e.currentTarget.dataset.action;
    const code = Number(e.currentTarget.dataset.code);
    if (!Number.isInteger(code) || code < 0 || code > 33) return;
    if (action === 'addedKong') {
      const meld = this.data.melds.find(item => item.type === 'peng' && item.code === code);
      if (!meld || this.data.awaitingSupplement || !this.data.drawnTile || this.data.drawnTile.code !== code) return;
      const melds = this.data.melds.map(item => item.id === meld.id
        ? Object.assign({}, item, { type: 'addedKong', label: '加杠', codes: item.codes.concat([code]) })
        : item);
      this._undoSnapshot = null;
      this._applyHandState(this.data.hand, null, {
        melds, callNeedsDiscard: false, awaitingSupplement: true, undoAvailable: false
      });
      wx.showToast({ title: '已加杠，请选补张', icon: 'none' });
      return;
    }
    const openMeldCount = this.data.melds.length;
    const drawnTile = this.data.drawnTile;
    const concealedKongOnTurn = action === 'anKong' && !!drawnTile;
    if ((drawnTile && !concealedKongOnTurn) || this.data.awaitingSupplement ||
        this.data.callNeedsDiscard || this.data.hand.length !== this._baseHandCount() || openMeldCount >= 4) return;
    const spec = {
      peng: { take: 2, exposed: 3, label: '碰' },
      mingKong: { take: 3, exposed: 4, label: '明杠' },
      anKong: { take: 4, exposed: 4, label: '暗杠' }
    }[action];
    if (!spec) return;
    const held = this.data.hand.filter(tile => tile.code === code).length;
    const known = tileCounts(visibleTiles(this.data.discards, this.data.melds));
    const external = action === 'anKong' ? 0 : 1;
    const drawnCount = drawnTile && drawnTile.code === code ? 1 : 0;
    if (held < spec.take || held + known[code] + external + drawnCount > 4) {
      wx.showToast({ title: '可用牌数不足，无法记录这副碰杠', icon: 'none' });
      return;
    }
    let hand = removeCopies(this.data.hand, code, spec.take);
    if (!hand) return;
    // 暗杠发生在已有摸牌的回合：当前摸牌仍留在门前，杠后还需补张。
    if (concealedKongOnTurn) hand = hand.concat([drawnTile]);
    const melds = this.data.melds.concat([{
      id: this._meldUid++, type: action, code, label: spec.label,
      codes: Array(spec.exposed).fill(code)
    }]);
    this._undoSnapshot = null;
    const callNeedsDiscard = action === 'peng';
    const awaitingSupplement = action !== 'peng';
    this._applyHandState(sortHand(hand), null, {
      melds, callNeedsDiscard, awaitingSupplement, undoAvailable: false
    });
    wx.showToast({
      title: callNeedsDiscard ? '已碰，请选择一张打出' : '已记录' + spec.label + '，请选补张',
      icon: 'none'
    });
  },

  onClearDraw() {
    if (!this.data.drawnTile) return;
    this._undoSnapshot = null;
    this._applyHandState(this.data.hand, null, { undoAvailable: false });
  },

  onConfirmDiscard() {
    const baseCount = this._baseHandCount();
    const callPending = this.data.callNeedsDiscard;
    const ready = callPending
      ? !this.data.drawnTile && this.data.hand.length === baseCount + 1
      : !!this.data.drawnTile && this.data.hand.length === baseCount;
    if (this.data.calculating || !ready || !this.data.selectedDiscard) return;
    const selected = discardSelection(this.data.hand, this.data.drawnTile, {
      uid: this.data.selectedDiscard.uid
    });
    if (!selected) return;
    const before = {
      hand: this.data.hand.map(copyTile),
      drawnTile: copyTile(this.data.drawnTile),
      selectedDiscard: Object.assign({}, selected),
      discards: this.data.discards.map(copyTile),
      melds: this.data.melds.map(meld => Object.assign({}, meld, { codes: meld.codes.slice() })),
      callNeedsDiscard: this.data.callNeedsDiscard,
      awaitingSupplement: this.data.awaitingSupplement
    };
    let hand;
    let discarded;
    if (selected.fromDraw) {
      if (!this.data.drawnTile) return;
      hand = this.data.hand.slice();
      discarded = this.data.drawnTile;
    } else {
      const index = this.data.hand.findIndex(tile => tile.uid === selected.uid);
      if (index < 0) return;
      hand = this.data.hand.slice();
      discarded = hand.splice(index, 1)[0];
      if (this.data.drawnTile) hand = sortHand(hand.concat([this.data.drawnTile]));
    }
    this._undoSnapshot = before;
    this._applyHandState(hand, null, {
      discards: this.data.discards.concat([copyTile(discarded)]),
      callNeedsDiscard: false,
      awaitingSupplement: false,
      undoAvailable: true
    });
  },

  onUndoDiscard() {
    if (!this.data.undoAvailable || !this._undoSnapshot) return;
    const snapshot = this._undoSnapshot;
    this._undoSnapshot = null;
    this._applyHandState(snapshot.hand.map(copyTile), copyTile(snapshot.drawnTile), {
      selectedDiscard: Object.assign({}, snapshot.selectedDiscard),
      discards: snapshot.discards.map(copyTile),
      melds: snapshot.melds.map(meld => Object.assign({}, meld, { codes: meld.codes.slice() })),
      callNeedsDiscard: snapshot.callNeedsDiscard,
      awaitingSupplement: snapshot.awaitingSupplement,
      undoAvailable: false
    });
  },

  onClear() {
    this._undoSnapshot = null;
    this._applyHandState([], null, {
      melds: [], callOptions: [], callNeedsDiscard: false, awaitingSupplement: false,
      discards: [], undoAvailable: false
    });
  },

  _applyHandState(hand, drawnTile, extras) {
    this._cancelCompute();
    const revision = this._revision;
    const discards = extras && extras.discards !== undefined ? extras.discards : this.data.discards;
    const melds = extras && extras.melds !== undefined ? extras.melds : this.data.melds;
    const callNeedsDiscard = extras && extras.callNeedsDiscard !== undefined
      ? extras.callNeedsDiscard : this.data.callNeedsDiscard;
    const awaitingSupplement = extras && extras.awaitingSupplement !== undefined
      ? extras.awaitingSupplement : this.data.awaitingSupplement;
    const next = Object.assign({
      hand,
      drawnTile,
      melds,
      callOptions: [],
      callNeedsDiscard,
      awaitingSupplement,
      discards,
      lastDiscard: discards.length ? copyTile(discards[discards.length - 1]) : null,
      selectedDiscard: null,
      groups: pickerGroups(hand, drawnTile, discards, melds),
      result: null,
      calculating: false,
      errorMessage: ''
    }, extras || {});
    this.setData(next, () => {
      const baseCount = 13 - 3 * melds.length;
      if (revision === this._revision &&
          (hand.length === baseCount || (callNeedsDiscard && hand.length === baseCount + 1))) this.computeResult();
    });
  },

  computeResult() {
    this._cancelCompute();
    const hand = this.data.hand;
    const drawnTile = this.data.drawnTile;
    const melds = this.data.melds;
    const openMeldCount = melds.length;
    const callNeedsDiscard = this.data.callNeedsDiscard;
    const baseCount = 13 - 3 * openMeldCount;
    const handCodes = hand.map(tile => tile.code);
    const codes = drawnTile ? handCodes.concat([drawnTile.code]) : handCodes;
    const expectedHandCount = baseCount + (callNeedsDiscard ? 1 : 0);
    const handCheck = mahjong.validateTiles(handCodes, expectedHandCount);
    const expectedCount = callNeedsDiscard || drawnTile ? 14 - 3 * openMeldCount : baseCount;
    const check = handCheck.valid ? mahjong.validateTiles(codes, expectedCount) : handCheck;
    if (!check.valid) {
      this.setData({ result: null, callOptions: [], calculating: false, errorMessage: check.message });
      return;
    }
    const visibleCounts = tileCounts(visibleTiles(this.data.discards, melds));
    const currentCounts = tileCounts(codes);
    const overLimit = currentCounts.findIndex((count, code) => count + visibleCounts[code] > 4);
    if (overLimit >= 0) {
      this.setData({
        result: null, callOptions: [], calculating: false,
        errorMessage: mahjong.nameOf(overLimit) + '在门前手牌、本局弃牌和碰杠牌中合计超过4张'
      });
      return;
    }
    const revision = this._revision;
    this.setData({ calculating: true, errorMessage: '', result: null });
    this._pendingCompute = setTimeout(() => {
      this._pendingCompute = null;
      if (revision !== this._revision) return;
      try {
        const waits = callNeedsDiscard ? [] : mahjong.findTingDetails(handCodes, openMeldCount)
          .map(wait => Object.assign({}, wait, { remaining: wait.remaining - visibleCounts[wait.code] }));
        let result;
        if (callNeedsDiscard) {
          result = adviceResult(codes, null, visibleCounts, openMeldCount, true);
        } else if (!drawnTile) {
          result = waits.length ? tingResult(waits, openMeldCount) : {
            mode: 'waiting',
            shanten: mahjong.shantenOf(handCodes, openMeldCount),
            message: openMeldCount
              ? `已有${openMeldCount}副碰杠，门前${baseCount}张尚未听牌，请选本次摸牌继续分析。`
              : '当前13张尚未听牌，请先选择本次摸牌，再比较打哪张。'
          };
        } else {
          const winningWait = waits.find(wait => wait.code === drawnTile.code);
          result = winningWait ? {
            mode: 'win',
            isWin: true,
            winningTile: copyTile(drawnTile),
            canDianpao: winningWait.canDianpao,
            canZimo: true,
            patternCount: winningWait.patterns.length,
            patterns: displayPatterns(winningWait.patterns),
            message: '本次摸到' + drawnTile.name + '，自摸完成胡牌结构。是否已报听及实战胡牌资格尚未录入，当前不计番数。'
          } : adviceResult(codes, drawnTile, visibleCounts, openMeldCount);
        }
        if (revision !== this._revision) return;
        const callOptions = callOptionsResult(hand, melds, visibleCounts, drawnTile, this.data.awaitingSupplement);
        let selectedDiscard = this.data.selectedDiscard && discardSelection(hand, drawnTile, {
          uid: this.data.selectedDiscard.uid
        });
        if (!selectedDiscard && result.mode === 'advice' && result.items.length) {
          selectedDiscard = discardSelection(hand, drawnTile, { code: result.items[0].key });
        }
        this.setData({ result, callOptions, calculating: false, selectedDiscard: selectedDiscard || null }, () => {
          if (revision === this._revision) this.scrollToResult();
        });
      } catch (error) {
        console.error('麻将计算失败', error);
        if (revision === this._revision) this.setData({
          result: null,
          callOptions: [],
          calculating: false,
          errorMessage: '计算未完成，请重新选择摸牌后重试。'
        });
      }
    }, 20);
  },

  scrollToResult() {
    if (!this.data.result) return;
    const query = wx.createSelectorQuery();
    query.select('#resultCard').boundingClientRect();
    query.selectViewport().scrollOffset();
    query.exec(res => {
      if (res[0] && res[1]) wx.pageScrollTo({
        scrollTop: Math.max(0, res[0].top + res[1].scrollTop - 100), duration: 300
      });
    });
  }
});
