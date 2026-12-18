import {exec, execRead} from './ksu.js';
import {parseKV} from './telemetry.js';

const script = "sh '/data/adb/modules/PJX110_PPS_KSU/bin/zeroflash_control.sh'";
const profiles = new Set(['0', '33', '55']);
const boostLevels = new Set(['0', '1', '2']);

function normalizeBoost(value) {
  const s = String(value ?? '0');
  return boostLevels.has(s) ? s : '0';
}

export function zeroflashState(data) {
  const schemaOk = data.schema === '1';
  const dtboActive = schemaOk && data.state === 'dtbo_active';
  const incompatible = schemaOk && data.state === 'incompatible';
  const ok = schemaOk && data.state === 'ok';
  const loaded = ok && data.loaded === '1';
  const activeProfile = profiles.has(data.active_profile) ? data.active_profile : '0';
  const configuredProfile = profiles.has(data.configured_profile) ? data.configured_profile : '0';
  const bootApply = schemaOk && data.boot_apply === '1' && configuredProfile !== '0';
  const ppsFirst = loaded ? data.active_pps_first === '1' : data.configured_pps_first === '1';
  const effectiveProfile = loaded ? activeProfile : '0';
  const boostLevel = loaded
    ? (effectiveProfile !== '0' ? normalizeBoost(data.active_boost) : '0')
    : (configuredProfile !== '0' ? normalizeBoost(data.configured_boost) : '0');
  const boost = boostLevel !== '0';
  const fullVbat = data.pps_full_vbat || (boost ? '4575' : '4470');
  const fused = schemaOk && data.fused === '1';
  const canSet = ok && data.can_set === '1';
  const configValid = data.config_valid === '1';
  const vcMaxCurr = data.vc_max_curr || '';
  const matchedFamily = data.matched_family || '';
  const matchedFirmware = data.matched_firmware || '';
  const hardwareTested = data.hardware_tested === '1';
  return {
    valid: ok || dtboActive || incompatible,
    ok,
    dtboActive,
    incompatible,
    loaded,
    activeProfile: effectiveProfile,
    configuredProfile,
    bootApply,
    ppsFirst,
    boost,
    boostLevel,
    fullVbat,
    fused,
    canSet,
    configValid,
    vcMaxCurr,
    matchedFamily,
    matchedFirmware,
    hardwareTested,
    message: data.message || '',
  };
}

export function zeroflashBoostLabel(level) {
  const lv = normalizeBoost(level);
  if (lv === '2') return '极速';
  if (lv === '1') return '均衡加速';
  return '关闭';
}

export function zeroflashProfileLabel(profile, loaded, boost = '0') {
  const lv = typeof boost === 'boolean' ? (boost ? '1' : '0') : normalizeBoost(boost);
  if (profile === '55') return lv === '2' ? '55W · 极速' : lv === '1' ? '55W · 均衡' : '55W 运行中';
  if (profile === '33') return lv === '2' ? '33W · 极速' : lv === '1' ? '33W · 均衡' : '33W 运行中';
  return loaded ? '已热停用' : '就绪';
}

function formatVbatVolt(mv) {
  const n = Number(mv);
  return Number.isFinite(n) && n > 3000 ? `${(n / 1000).toFixed(2)}V` : '4.47V';
}

export function mountZeroflash({busy, setBusy}) {
  const $ = id => document.getElementById(id);
  function setText(id, value) {
    const node = $(id);
    if (!node) return;
    const text = String(value);
    if (node.textContent !== text) node.textContent = text;
  }
  function setProp(id, prop, value) {
    const node = $(id);
    if (node && node[prop] !== value) node[prop] = value;
  }

  let data = {}, state = zeroflashState({}), flight = null, changing = false, notice = '', revision = 0;

  function render() {
    if (!$('zfStatus')) return;
    const waiting = changing || busy();
    const canInteract = state.canSet && !waiting;
    const boostLevel = (state.ok && state.activeProfile !== '0') ? state.boostLevel : '0';

    if (changing) {
      setText('zfLabel', '正在切换…');
      setText('zfStatus', '应用中');
      setProp('zfStatus', 'className', 'chip warn');
    } else if (state.dtboActive) {
      setText('zfLabel', 'DTBO 模式占用中');
      setText('zfStatus', 'DTBO 互斥');
      setProp('zfStatus', 'className', 'chip warn');
    } else if (state.incompatible) {
      setText('zfLabel', '当前固件不适用');
      setText('zfStatus', '仅 DTBO');
      setProp('zfStatus', 'className', 'chip');
    } else if (!state.ok) {
      setText('zfLabel', '尚未读取');
      setText('zfStatus', '不可用');
      setProp('zfStatus', 'className', 'chip bad');
    } else {
      const label = zeroflashProfileLabel(state.activeProfile, state.loaded, boostLevel);
      const fwSuffix = state.matchedFirmware
        ? ` · ${state.matchedFirmware}${state.hardwareTested ? '（实测）' : '（静态校验）'}`
        : '';
      setText('zfLabel', `${label}${fwSuffix}`);
      if (state.fused) {
        setText('zfStatus', '已熔断');
        setProp('zfStatus', 'className', 'chip bad');
      } else if (state.activeProfile === '55' || state.activeProfile === '33') {
        setText('zfStatus', label);
        setProp('zfStatus', 'className', 'chip good');
      } else {
        setText('zfStatus', state.loaded ? '已热停用' : '就绪');
        setProp('zfStatus', 'className', 'chip');
      }
    }

    for (const [target, id] of [['0', 'zfStockBtn'], ['33', 'zfPps33Btn'], ['55', 'zfPps55Btn']]) {
      const btn = $(id);
      if (!btn) continue;
      const selected = state.ok && state.activeProfile === target;
      btn.classList.toggle('selected', selected);
      btn.setAttribute('aria-pressed', String(selected));
      btn.disabled = !canInteract || selected;
    }

    const boostBox = $('zfBoostBox');
    boostBox?.classList.toggle('active', boostLevel === '1');
    boostBox?.classList.toggle('turbo', boostLevel === '2');
    setText('zfBoostBadge', zeroflashBoostLabel(boostLevel));
    for (const [lv, id] of [['0', 'zfBoostOffBtn'], ['1', 'zfBoostBalBtn'], ['2', 'zfBoostTurboBtn']]) {
      const btn = $(id);
      if (!btn) continue;
      const selected = state.ok && state.activeProfile !== '0' && boostLevel === lv;
      btn.classList.toggle('selected', selected);
      btn.setAttribute('aria-pressed', String(selected));
      btn.disabled = !canInteract || state.activeProfile === '0' || selected;
    }

    setProp('zfBootApply', 'checked', state.bootApply);
    setProp('zfBootApply', 'disabled', !canInteract || state.activeProfile === '0');
    setProp('zfPpsFirst', 'checked', state.ppsFirst);
    setProp('zfPpsFirst', 'disabled', !canInteract);

    const fuseBtn = $('zfClearFuseBtn');
    if (fuseBtn) {
      fuseBtn.hidden = !state.fused;
      fuseBtn.disabled = waiting;
    }

    const hint = notice || (state.dtboActive ? state.message
      : state.incompatible ? state.message
      : !state.ok ? (state.message || '状态不可读，请刷新。')
      : state.fused ? '上次开机加载未完成，已自动熔断并关闭开机自启。'
      : !state.configValid ? '配置异常，重新切换即可修复。'
      : '');
    setText('zfHint', hint);
    $('zfHint')?.classList.toggle('error', !changing && (!state.ok || state.fused));
  }

  async function refresh(keepNotice = false) {
    if (changing) return;
    if (flight) return flight;
    if (!keepNotice) notice = '';
    const currentRevision = revision;
    flight = (async () => {
      try {
        const result = await execRead("sh '/data/adb/modules/PJX110_PPS_KSU/bin/web_read.sh' zeroflash_control.sh status", 8000);
        if (currentRevision !== revision || changing) return;
        data = parseKV(result.stdout);
        if (result.errno !== 0 && !data.state) throw new Error(data.message || '读取失败');
        const next = zeroflashState(data);
        if (!next.valid) throw new Error(data.message || '动态模式状态异常');
        state = next;
      } catch (error) {
        if (currentRevision === revision && !changing) {
          data = {message: String(error.message || error)};
          state = {...state, ok: false, canSet: false, message: data.message};
        }
      } finally {
        flight = null;
        render();
      }
    })();
    render();
    return flight;
  }

  async function apply(targetProfile, bootApply, ppsFirst, boost) {
    if (!state.canSet || changing || busy()) { render(); return; }
    const effectiveBoot = targetProfile === '0' ? 0 : (bootApply ? 1 : 0);
    const effectiveFirst = ppsFirst ? 1 : 0;
    const effectiveBoost = targetProfile === '0' ? '0' : normalizeBoost(boost);
    revision++;
    changing = true;
    notice = '';
    setBusy(true);
    render();
    try {
      const result = await exec(`${script} set ${targetProfile} ${effectiveBoot} ${effectiveFirst} ${effectiveBoost}`);
      const output = parseKV(result.stdout);
      if (result.errno !== 0 || output.result !== 'applied') {
        throw new Error(output.message || result.stderr || '动态模式切换失败，请先拔掉充电线后重试');
      }
      data = output;
      state = zeroflashState(data);
      const boostSuffix = effectiveBoost === '2' ? ' · 极速' : effectiveBoost === '1' ? ' · 均衡加速' : '';
      notice = targetProfile === '0'
        ? '已切换原厂。'
        : `已切换 ${targetProfile}W${boostSuffix}。`;
    } catch (error) {
      notice = String(error.message || error);
    } finally {
      changing = false;
      setBusy(false);
      render();
      await flight;
      await refresh(true);
    }
  }

  async function clearFuse() {
    if (changing || busy()) return;
    revision++;
    changing = true;
    notice = '';
    setBusy(true);
    render();
    try {
      const result = await exec(`${script} clear_fuse`);
      const output = parseKV(result.stdout);
      if (result.errno !== 0 || output.result !== 'cleared') {
        throw new Error(output.message || '清除熔断失败');
      }
      data = output;
      state = zeroflashState(data);
      notice = '已清除开机熔断标记，可重新选择档位。';
    } catch (error) {
      notice = String(error.message || error);
    } finally {
      changing = false;
      setBusy(false);
      render();
      await flight;
      await refresh(true);
    }
  }

  for (const [target, id] of [['0', 'zfStockBtn'], ['33', 'zfPps33Btn'], ['55', 'zfPps55Btn']]) {
    $(id)?.addEventListener('click', () => {
      const keepBoot = target !== '0' && Boolean($('zfBootApply')?.checked);
      const first = Boolean($('zfPpsFirst')?.checked);
      const keepBoost = target !== '0' ? state.boostLevel : '0';
      void apply(target, keepBoot, first, keepBoost);
    });
  }
  for (const [lv, id] of [['0', 'zfBoostOffBtn'], ['1', 'zfBoostBalBtn'], ['2', 'zfBoostTurboBtn']]) {
    $(id)?.addEventListener('click', () => {
      if (state.activeProfile === '0') { render(); return; }
      void apply(
        state.activeProfile,
        Boolean($('zfBootApply')?.checked),
        Boolean($('zfPpsFirst')?.checked),
        lv,
      );
    });
  }
  $('zfBootApply')?.addEventListener('change', () => {
    if (state.activeProfile === '0') { render(); return; }
    void apply(
      state.activeProfile,
      Boolean($('zfBootApply')?.checked),
      Boolean($('zfPpsFirst')?.checked),
      state.boostLevel,
    );
  });
  $('zfPpsFirst')?.addEventListener('change', () => {
    void apply(
      state.activeProfile,
      Boolean($('zfBootApply')?.checked),
      Boolean($('zfPpsFirst')?.checked),
      state.boostLevel,
    );
  });
  $('zfClearFuseBtn')?.addEventListener('click', () => { void clearFuse(); });

  render();
  return {refresh, render};
}
