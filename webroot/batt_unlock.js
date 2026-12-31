import {exec, execRead, toast} from './ksu.js';
import {parseKV} from './telemetry.js';

const SCRIPT = "sh '/data/adb/modules/PJX110_PPS_KSU/bin/batt_unlock_control.sh'";
const PARAM_META = {
  term: {
    title: '电量计截止电压', min: 2500, max: 3500, presets: [0, 2850, 2890, 2800],
    badge: st => `GAUGE_TERM_VOLTAGE · 原厂 ${st.stockTerm || 2890} mV`,
    hint: '稳妥设置值为 2850 mV 以上，设置过低可能导致跳过超级省电',
    current: st => st.ovrTerm,
  },
  shut: {
    title: '软件关机电压', min: 2500, max: 3500, presets: [0, 2800, 2850, 3000],
    badge: st => `GAUGE_SHUTDOWN_VOLTAGE · 原厂 ${st.stockShut || 3000} mV`,
    hint: '可与截止电压相同或略低（如 2800 mV），设置过低可能跳过超级省电',
    current: st => st.ovrShut,
  },
  fv_max: {
    title: '浮充电压上限', min: 4100, max: 4550, presets: [0, 4500, 4520, 4525],
    badge: st => `FV_MAX · 原厂 ${st.stockFvMax || 4500} mV`,
    hint: '稳妥设置值为 4525 mV 以下，过高可能导致浮充无法进行',
    current: st => st.ovrFvMax, syncLabel: '同时强制锁定浮充下限 (FV_MIN)',
  },
  fv_min: {
    title: '浮充电压下限', min: 4100, max: 4550, presets: [0, 4500, 4520, 4525],
    badge: st => `FV_MIN · 原厂 ${st.stockFvMin || 4500} mV`,
    hint: '稳妥设置值为 4525 mV 以下，一般与浮充上限设为相同数值',
    current: st => st.ovrFvMin, syncLabel: '同步修改浮充电压上限 (FV_MAX)',
  },
  dec_delta: {
    title: '浮充降压修正', min: 0, max: 100, presets: [0, 10, 20, 30],
    badge: st => `dec_delta · 当前 FV_DEC ${st.fvDec || 0} mV`,
    hint: '直接修改 FV_MAX / FV_MIN 后无需设置，一般设为 FV_DEC 的正数值',
    current: st => st.decDelta,
  },
};

const toInt = (v, def = 0) => {
  const n = Number.parseInt(String(v ?? ''), 10);
  return Number.isFinite(n) ? n : def;
};
const validRange = (v, min, max) => Number.isInteger(v) && (v === 0 || (v >= min && v <= max));

export function battUnlockState(data = {}) {
  const supported = data.cap_batt_unlock === '1';
  const ovrTerm = toInt(data.bu_ovr_term, 0);
  const ovrShut = toInt(data.bu_ovr_shut, 0);
  const ovrFvMax = toInt(data.bu_ovr_fv_max, 0);
  const ovrFvMin = toInt(data.bu_ovr_fv_min, 0);
  const effTerm = toInt(data.bu_eff_term, 0);
  const effShut = toInt(data.bu_eff_shut, 0);
  const effFvMax = toInt(data.bu_eff_fv_max, 0);
  const effFvMin = toInt(data.bu_eff_fv_min, 0);
  const stockTerm = toInt(data.bu_stock_term, effTerm);
  const stockShut = toInt(data.bu_stock_shut, effShut);
  const stockFvMax = toInt(data.bu_stock_fv_max, effFvMax);
  const stockFvMin = toInt(data.bu_stock_fv_min, effFvMin);
  const targetTerm = toInt(data.bu_target_term, 0);
  const targetShut = toInt(data.bu_target_shut, 0);
  const decDelta = toInt(data.bu_dec_delta, 0);
  const fvDec = toInt(data.bu_fv_dec, 0);
  const hasRes = data.bu_has_reserve_soc === '1';
  const resChg = toInt(data.bu_reserve_chg, 3);
  const resDis = toInt(data.bu_reserve_dis, 3);
  const reserveOff = hasRes && resChg === 0 && resDis === 0;
  const hasDeep = data.bu_has_deep_cnt === '1';
  const deepCnt = toInt(data.bu_deep_cnt, 0);
  const recTerm = toInt(data.bu_rec_term, 2850);
  const recShut = toInt(data.bu_rec_shut, 2800);
  const recFvMax = toInt(data.bu_rec_fv_max, 4520);
  const recFvMin = toInt(data.bu_rec_fv_min, 0);
  const anyOverride = ovrTerm > 0 || ovrShut > 0 || ovrFvMax > 0 || ovrFvMin > 0 || decDelta > 0;
  const isStandard = ovrTerm === recTerm && ovrShut === recShut
    && ovrFvMax === recFvMax && ovrFvMin === recFvMin && decDelta === 0;
  const tier = !anyOverride ? 0 : (isStandard ? 1 : 2);
  const lockImminent = !anyOverride && ((targetTerm > effTerm && effTerm > 0) || (targetShut > effShut && effShut > 0));
  const alreadyLocked = !anyOverride && effTerm >= 3150;
  return {
    supported, tier, anyOverride, isStandard, lockImminent, alreadyLocked,
    hasTerm: data.bu_has_term === '1', hasShut: data.bu_has_shut === '1',
    hasFvMax: data.bu_has_fv_max === '1', hasFvMin: data.bu_has_fv_min === '1',
    hasDecDelta: data.bu_has_dec_delta === '1', hasRes, hasDeep,
    ovrTerm, ovrShut, ovrFvMax, ovrFvMin,
    effTerm, effShut, effFvMax, effFvMin,
    stockTerm, stockShut, stockFvMax, stockFvMin,
    targetTerm, targetShut, decDelta, fvDec,
    reserveOff, deepCnt, recTerm, recShut, recFvMax, recFvMin,
    bootApply: data.bu_boot_apply === '1',
    fused: data.bu_fuse_tripped === '1',
    loaded: data.bu_loaded === '1',
  };
}

function attachLightDismissFallback(dialog) {
  if (!dialog || ('closedBy' in HTMLDialogElement.prototype)) return;
  const outside = e => {
    const r = dialog.getBoundingClientRect();
    return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
  };
  let downOutside = false;
  dialog.addEventListener('pointerdown', e => { downOutside = outside(e); });
  dialog.addEventListener('pointerup', e => { if (downOutside && outside(e)) dialog.close(); });
}

export function mountBattUnlock({busy, setBusy}) {
  const $ = id => document.getElementById(id);
  const setText = (id, v) => { const n = $(id); if (n && n.textContent !== String(v)) n.textContent = String(v); };

  let state = battUnlockState({}), flight = null, changing = false, revision = 0;
  let pendingConfirm = null, activeParamKey = null;

  for (const id of ['buHelp', 'buConfirmDialog', 'buParamDialog', 'buBatchDialog']) {
    attachLightDismissFallback($(id));
  }

  function renderParamRow(rowId, subId, pillId, visible, subText, warnSub, pillText, overridden) {
    const row = $(rowId);
    if (!row) return;
    row.hidden = !visible;
    if (!visible) return;
    const sub = $(subId);
    if (sub) {
      sub.textContent = subText;
      sub.classList.toggle('warn-sub', Boolean(warnSub));
    }
    const pill = $(pillId);
    if (pill) {
      pill.textContent = pillText;
      pill.classList.toggle('active', Boolean(overridden));
      pill.disabled = changing || busy();
    }
  }

  function render() {
    const card = $('buCard');
    if (!card) return;
    card.hidden = !state.supported;
    if (!state.supported) return;

    const locked = changing || busy();
    const st = $('buStatus');
    if (changing) {
      setText('buStatus', '应用中…');
      if (st) st.className = 'chip warn';
    } else if (state.fused) {
      setText('buStatus', '已熔断');
      if (st) st.className = 'chip bad';
    } else if (state.tier === 1) {
      setText('buStatus', '已解容 · 标准');
      if (st) st.className = 'chip good';
    } else if (state.tier === 2) {
      setText('buStatus', '已解容 · 自定义');
      if (st) st.className = 'chip accent';
    } else if (state.alreadyLocked) {
      setText('buStatus', '已锁容');
      if (st) st.className = 'chip bad';
    } else if (state.lockImminent) {
      setText('buStatus', '即将锁容');
      if (st) st.className = 'chip warn';
    } else {
      setText('buStatus', '原厂');
      if (st) st.className = 'chip';
    }

    const fuseBanner = $('buFuseBanner');
    if (fuseBanner) fuseBanner.hidden = !state.fused;
    const fuseBtn = $('buClearFuseBtn');
    if (fuseBtn) fuseBtn.disabled = locked;

    for (const [tier, id] of [[0, 'buSegStock'], [1, 'buSegStd'], [2, 'buSegCustom']]) {
      const btn = $(id);
      if (!btn) continue;
      const sel = state.tier === tier;
      btn.classList.toggle('selected', sel);
      btn.setAttribute('aria-pressed', String(sel));
      btn.disabled = locked;
    }

    const termSub = state.ovrTerm > 0 && state.targetTerm > state.ovrTerm
      ? `GAUGE_TERM · 拦 ${state.targetTerm} mV`
      : (state.ovrTerm === 0 && state.targetTerm > state.effTerm && state.effTerm > 0)
        ? `GAUGE_TERM · 目标 ${state.targetTerm} mV` : 'GAUGE_TERM_VOLTAGE';
    renderParamRow('buRowTerm', 'buSubTerm', 'buPillTerm', state.hasTerm, termSub,
      state.ovrTerm === 0 && state.targetTerm > state.effTerm && state.effTerm > 0,
      state.ovrTerm > 0 ? `${state.ovrTerm} mV` : (state.effTerm > 0 ? `原厂 ${state.effTerm}` : '厂商策略'),
      state.ovrTerm > 0);

    const shutSub = state.ovrShut > 0 && state.targetShut > state.ovrShut
      ? `GAUGE_SHUTDOWN · 拦 ${state.targetShut}`
      : (state.ovrShut === 0 && state.targetShut > state.effShut && state.effShut > 0)
        ? `GAUGE_SHUTDOWN · 目标 ${state.targetShut}` : 'GAUGE_SHUTDOWN_VOLTAGE';
    renderParamRow('buRowShut', 'buSubShut', 'buPillShut', state.hasShut, shutSub,
      state.ovrShut === 0 && state.targetShut > state.effShut && state.effShut > 0,
      state.ovrShut > 0 ? `${state.ovrShut} mV` : (state.effShut > 0 ? `原厂 ${state.effShut}` : '厂商策略'),
      state.ovrShut > 0);

    renderParamRow('buRowFvMax', 'buSubFvMax', 'buPillFvMax', state.hasFvMax, 'FV_MAX', false,
      state.ovrFvMax > 0 ? `${state.ovrFvMax} mV` : (state.effFvMax > 0 ? `原厂 ${state.effFvMax}` : '厂商策略'),
      state.ovrFvMax > 0);

    const fvMinFollowing = state.ovrFvMin === 0 && state.ovrFvMax > 0 && state.effFvMin === state.ovrFvMax;
    renderParamRow('buRowFvMin', 'buSubFvMin', 'buPillFvMin', state.hasFvMin,
      fvMinFollowing ? 'FV_MIN · 随上限保留过压保护' : 'FV_MIN', false,
      state.ovrFvMin > 0 ? `${state.ovrFvMin} mV`
        : (fvMinFollowing ? `跟随 ${state.effFvMin}` : (state.effFvMin > 0 ? `原厂 ${state.effFvMin}` : '厂商策略')),
      state.ovrFvMin > 0);

    const ddSub = state.fvDec > 0 ? `dec_delta · FV_DEC ${state.fvDec} mV` : 'dec_delta';
    renderParamRow('buRowDec', 'buSubDec', 'buPillDec', state.hasDecDelta, ddSub, false,
      state.decDelta > 0 ? `+${state.decDelta} mV` : '厂商策略', state.decDelta > 0);

    const showBoot = state.anyOverride || state.reserveOff || state.bootApply;
    const bootRow = $('buBootRow');
    if (bootRow) bootRow.hidden = !showBoot;
    const bootSw = $('buBootApply');
    if (bootSw) { bootSw.checked = state.bootApply; bootSw.disabled = locked || !showBoot; }

    const resRow = $('buReserveRow');
    if (resRow) resRow.hidden = !state.hasRes;
    const resSw = $('buReserveOff');
    if (resSw) { resSw.checked = state.reserveOff; resSw.disabled = locked; }

    const deepRow = $('buDeepRow');
    const showDeep = state.hasDeep && state.deepCnt > 0;
    if (deepRow) deepRow.hidden = !showDeep;
    if (showDeep) {
      setText('buDeepClearBtn', `清零 ${state.deepCnt} 次`);
      const dBtn = $('buDeepClearBtn');
      if (dBtn) dBtn.disabled = locked;
    }
  }

  async function refresh() {
    if (changing) return;
    if (flight) return flight;
    const curRev = revision;
    flight = (async () => {
      try {
        const res = await execRead("sh '/data/adb/modules/PJX110_PPS_KSU/bin/web_read.sh' batt_unlock_control.sh status", 5000);
        if (curRev !== revision || changing) return;
        if (res.errno === 0) state = battUnlockState(parseKV(res.stdout));
      } catch (_) {}
      finally { flight = null; render(); }
    })();
    return flight;
  }

  async function runCmd(args, fallbackOk) {
    if (changing || busy()) return;
    revision++;
    changing = true;
    setBusy(true);
    render();
    try {
      const res = await exec(`${SCRIPT} ${args}`);
      if (res.errno !== 0) {
        const err = (res.stderr || res.stdout || '操作失败').trim();
        toast(err);
      } else {
        toast((res.stdout || fallbackOk || '已更新').trim());
      }
    } catch (error) {
      toast(String(error.message || error));
    } finally {
      changing = false;
      setBusy(false);
      render();
      await flight;
      await refresh();
    }
  }

  function openConfirm({badge, badgeTone, title, bullets, confirmLabel, onConfirm}) {
    const dlg = $('buConfirmDialog');
    if (!dlg) return;
    pendingConfirm = onConfirm;
    const bEl = $('buConfirmBadge');
    if (bEl) { bEl.textContent = badge; bEl.className = `bu-badge ${badgeTone || ''}`; }
    setText('buConfirmTitle', title);
    const list = $('buConfirmList');
    if (list) {
      list.textContent = '';
      for (const item of bullets) {
        const p = document.createElement('p');
        p.textContent = `· ${item}`;
        list.appendChild(p);
      }
    }
    setText('buConfirmOk', confirmLabel || '确认');
    dlg.returnValue = '';
    dlg.showModal();
  }

  function openSingleParam(key) {
    const meta = PARAM_META[key];
    const dlg = $('buParamDialog');
    if (!meta || !dlg) return;
    activeParamKey = key;
    const cur = meta.current(state);
    setText('buParamBadge', meta.badge(state));
    setText('buParamTitle', meta.title);
    setText('buParamUnit', key === 'dec_delta' ? 'mV（0–100）' : `mV（${meta.min}–${meta.max}）`);
    setText('buParamHint', meta.hint);
    setText('buParamErr', '');

    const input = $('buParamInput');
    if (input) {
      input.value = String(cur > 0 ? cur : 0);
      input.setAttribute('aria-invalid', 'false');
    }

    const chipBox = $('buParamChips');
    if (chipBox) {
      chipBox.textContent = '';
      for (const pv of meta.presets) {
        const b = document.createElement('button');
        b.type = 'button';
        b.className = `bu-chip${pv === cur ? ' selected' : ''}`;
        b.textContent = pv === 0 ? '厂商策略' : String(pv);
        b.addEventListener('click', () => {
          if (input) { input.value = String(pv); input.setAttribute('aria-invalid', 'false'); }
          setText('buParamErr', '');
          for (const el of chipBox.querySelectorAll('.bu-chip')) {
            el.classList.toggle('selected', el === b);
          }
        });
        chipBox.appendChild(b);
      }
    }

    const syncWrap = $('buParamSyncWrap');
    const syncCb = $('buParamSync');
    if (syncWrap && syncCb) {
      const isFv = Boolean(meta.syncLabel);
      syncWrap.hidden = !isFv;
      if (isFv) {
        setText('buParamSyncLabel', meta.syncLabel);
        syncCb.checked = false;
      }
    }
    dlg.returnValue = '';
    dlg.showModal();
  }

  function openBatchCustom() {
    const dlg = $('buBatchDialog');
    if (!dlg) return;
    $('buBatchTerm').value = String(state.ovrTerm || 0);
    $('buBatchShut').value = String(state.ovrShut || 0);
    $('buBatchFvMax').value = String(state.ovrFvMax || 0);
    $('buBatchFvMin').value = String(state.ovrFvMin || 0);
    $('buBatchDec').value = String(state.decDelta || 0);
    setText('buBatchErr', '');
    dlg.returnValue = '';
    dlg.showModal();
  }

  // Event bindings
  $('buSegStock')?.addEventListener('click', () => {
    if (changing || busy() || state.tier === 0) return;
    openConfirm({
      badge: '恢复 ColorOS 默认策略', badgeTone: 'amber', title: '切回原厂挡位',
      bullets: ['清除全部电压覆盖（截止 / 关机 / 浮充上下限与降压修正）', '恢复原厂后同步取消开机自动保持（若未开启预留电量解除）'],
      confirmLabel: '确认恢复',
      onConfirm: () => { void runCmd('preset stock', '已恢复原厂策略'); },
    });
  });
  $('buSegStd')?.addEventListener('click', () => {
    if (changing || busy() || state.tier === 1) return;
    const termNote = state.targetTerm > state.recTerm
      ? `截止电压 ${state.recTerm} mV（拦截系统目标 ${state.targetTerm} mV）`
      : `截止电压 ${state.recTerm} mV（电量计三路校验写入）`;
    const fvNote = state.recFvMin > 0
      ? `软件关机 ${state.recShut} mV · 浮充上下限 ${state.recFvMax} / ${state.recFvMin} mV`
      : `软件关机 ${state.recShut} mV · 浮充上限 ${state.recFvMax} mV（下限自动跟随并保留过压保护）`;
    openConfirm({
      badge: 'Ace 3 Pro · 标准解容策略', badgeTone: 'accent', title: '启用标准解容',
      bullets: [termNote, fvNote, '免重启实时生效，随时可切回「原厂」恢复默认'],
      confirmLabel: '确认启用',
      onConfirm: () => { void runCmd('preset standard', '已启用标准解容'); },
    });
  });
  $('buSegCustom')?.addEventListener('click', () => {
    if (changing || busy()) return;
    openBatchCustom();
  });

  for (const [key, rowId] of [['term', 'buRowTerm'], ['shut', 'buRowShut'], ['fv_max', 'buRowFvMax'], ['fv_min', 'buRowFvMin'], ['dec_delta', 'buRowDec']]) {
    $(rowId)?.addEventListener('click', () => {
      if (changing || busy()) return;
      openSingleParam(key);
    });
  }

  $('buBootApply')?.addEventListener('change', e => {
    const next = e.target.checked ? 1 : 0;
    void runCmd(`param boot ${next}`, next ? '已开启开机自动保持' : '已关闭开机自动保持');
  });

  // Prevent instant visual toggle on 3% reserve_soc; require confirmation dialog first
  $('buReserveOff')?.addEventListener('click', e => {
    e.preventDefault();
    if (changing || busy()) return;
    const disableRes = !state.reserveOff;
    openConfirm(disableRes ? {
      badge: 'reserve_soc_debug · 3,3 → 0,0', badgeTone: 'amber', title: '解除 3% 预留电量',
      bullets: ['关闭原厂 3% 电量缓冲与 UI 平滑映射，直接显示真实百分比', '低电量（1%–3%）或高负载时更容易直接关机，日常建议保持关闭'],
      confirmLabel: '确认解除',
      onConfirm: () => { void runCmd('param reserve_soc 1', '已解除 3% 预留电量'); },
    } : {
      badge: 'reserve_soc_debug · 0,0 → 3,3', badgeTone: 'green', title: '恢复 3% 预留电量',
      bullets: ['恢复 ColorOS 原厂 3% 电量缓冲与平滑映射，避免低电量突然关机'],
      confirmLabel: '确认恢复',
      onConfirm: () => { void runCmd('param reserve_soc 0', '已恢复原厂 3% 预留电量'); },
    });
  });

  $('buDeepClearBtn')?.addEventListener('click', () => {
    if (changing || busy() || state.deepCnt <= 0) return;
    openConfirm({
      badge: 'BQ28Z610 · 0x004A', badgeTone: 'amber', title: '重置深放计数',
      bullets: [`将电量计当前深放计数（${state.deepCnt} 次）归零，降低 ColorOS 阶梯锁容等级`],
      confirmLabel: '确认清零',
      onConfirm: () => { void runCmd('param clear_deep 0', '已归零深放计数'); },
    });
  });

  $('buClearFuseBtn')?.addEventListener('click', () => {
    void runCmd('param clear_fuse 0', '已清除解容熔断标记');
  });

  $('buConfirmCancel')?.addEventListener('click', () => { pendingConfirm = null; $('buConfirmDialog')?.close(); });
  $('buConfirmOk')?.addEventListener('click', () => {
    const fn = pendingConfirm;
    pendingConfirm = null;
    $('buConfirmDialog')?.close();
    if (fn) fn();
  });

  $('buParamInput')?.addEventListener('input', e => {
    e.target.setAttribute('aria-invalid', 'false');
    setText('buParamErr', '');
  });
  $('buParamCancel')?.addEventListener('click', () => { $('buParamDialog')?.close(); });
  $('buParamForm')?.addEventListener('submit', e => {
    e.preventDefault();
    const meta = PARAM_META[activeParamKey];
    if (!meta) return;
    const raw = ($('buParamInput')?.value || '').trim();
    const parsed = raw === '' ? 0 : (/^\d{1,4}$/.test(raw) ? Number.parseInt(raw, 10) : -1);
    if (!validRange(parsed, meta.min, meta.max)) {
      $('buParamInput')?.setAttribute('aria-invalid', 'true');
      setText('buParamErr', `数值需为 0（厂商策略）或 ${meta.min}–${meta.max} mV`);
      $('buParamInput')?.focus();
      return;
    }
    const targetKey = (meta.syncLabel && $('buParamSync')?.checked) ? 'fv_both' : activeParamKey;
    $('buParamDialog')?.close();
    void runCmd(`param ${targetKey} ${parsed}`, '参数已更新');
  });

  $('buBatchFillStd')?.addEventListener('click', () => {
    $('buBatchTerm').value = '2850'; $('buBatchShut').value = '2800';
    $('buBatchFvMax').value = '4520'; $('buBatchFvMin').value = '0'; $('buBatchDec').value = '0';
    setText('buBatchErr', '');
  });
  $('buBatchFillZero')?.addEventListener('click', () => {
    $('buBatchTerm').value = '0'; $('buBatchShut').value = '0';
    $('buBatchFvMax').value = '0'; $('buBatchFvMin').value = '0'; $('buBatchDec').value = '0';
    setText('buBatchErr', '');
  });
  $('buBatchCancel')?.addEventListener('click', () => { $('buBatchDialog')?.close(); });
  $('buBatchForm')?.addEventListener('submit', e => {
    e.preventDefault();
    const read = id => {
      const s = ($(id)?.value || '').trim();
      return s === '' ? 0 : (/^\d{1,4}$/.test(s) ? Number.parseInt(s, 10) : -1);
    };
    const t = read('buBatchTerm'), s = read('buBatchShut'), fx = read('buBatchFvMax'), fn = read('buBatchFvMin'), dd = read('buBatchDec');
    if (!validRange(t, 2500, 3500) || !validRange(s, 2500, 3500) || !validRange(fx, 4100, 4550) || !validRange(fn, 4100, 4550) || dd < 0 || dd > 100) {
      setText('buBatchErr', '参数超出范围（截止/关机 2500–3500，浮充 4100–4550，降压 0–100）');
      return;
    }
    $('buBatchDialog')?.close();
    void runCmd(`batch ${t},${s},${fx},${fn},${dd}`, '已应用自定义解容参数');
  });

  render();
  return {refresh, render};
}
