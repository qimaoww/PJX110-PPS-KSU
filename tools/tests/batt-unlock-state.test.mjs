import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {battUnlockState} from '../../webroot/batt_unlock.js';

const root = fileURLToPath(new URL('../..', import.meta.url));
const webReadScript = fileURLToPath(new URL('../../bin/web_read.sh', import.meta.url));

test('battUnlockState derives stock, imminent lock, standard, custom, and fused states', () => {
  const base = {
    cap_batt_unlock: '1', bu_has_term: '1', bu_has_shut: '1', bu_has_fv_max: '1', bu_has_fv_min: '1',
    bu_has_dec_delta: '1', bu_has_reserve_soc: '1', bu_has_deep_cnt: '1',
    bu_eff_term: '2890', bu_eff_shut: '3000', bu_eff_fv_max: '4500', bu_eff_fv_min: '4500',
    bu_stock_term: '2890', bu_stock_shut: '3000', bu_stock_fv_max: '4500', bu_stock_fv_min: '4500',
    bu_ovr_term: '0', bu_ovr_shut: '0', bu_ovr_fv_max: '0', bu_ovr_fv_min: '0',
    bu_target_term: '3300', bu_target_shut: '3200', bu_dec_delta: '0', bu_fv_dec: '0',
    bu_reserve_chg: '3', bu_reserve_dis: '3', bu_deep_cnt: '240',
    bu_boot_apply: '0', bu_fuse_tripped: '0',
    bu_rec_term: '2850', bu_rec_shut: '2800', bu_rec_fv_max: '4520', bu_rec_fv_min: '0',
  };
  const s0 = battUnlockState(base);
  assert.equal(s0.supported, true);
  assert.equal(s0.tier, 0);
  assert.equal(s0.lockImminent, true);
  assert.equal(s0.reserveOff, false);
  assert.equal(s0.deepCnt, 240);

  const s1 = battUnlockState({
    ...base,
    bu_ovr_term: '2850', bu_ovr_shut: '2800', bu_ovr_fv_max: '4520', bu_ovr_fv_min: '0',
    bu_eff_term: '2850', bu_eff_shut: '2800', bu_eff_fv_max: '4520', bu_eff_fv_min: '4520',
    bu_boot_apply: '1',
  });
  assert.equal(s1.tier, 1);
  assert.equal(s1.isStandard, true);
  assert.equal(s1.bootApply, true);

  const s2 = battUnlockState({
    ...base,
    bu_ovr_term: '2850', bu_ovr_shut: '2800', bu_ovr_fv_max: '4515', bu_ovr_fv_min: '4515',
    bu_reserve_chg: '0', bu_reserve_dis: '0',
  });
  assert.equal(s2.tier, 2);
  assert.equal(s2.reserveOff, true);
});

test('web_read.sh rejects batt_unlock mutations', () => {
  for (const args of [
    ['batt_unlock_control.sh', 'preset', 'standard'],
    ['batt_unlock_control.sh', 'param', 'term', '2850'],
    ['batt_unlock_control.sh', 'batch', '2850,2800,4520,4520,0'],
    ['batt_unlock_control.sh', 'boot'],
  ]) {
    const r = spawnSync('bash', [webReadScript, ...args], {encoding: 'utf8'});
    assert.equal(r.status, 2, JSON.stringify(args));
  }
});

test('module.prop and update.json match KernelSU official schema', () => {
  const propRaw = fs.readFileSync(`${root}/module.prop`, 'utf8');
  assert.equal(propRaw.includes('\r'), false, 'module.prop must use LF');
  const ver = propRaw.match(/^version=(.+)$/m)?.[1];
  const code = Number(propRaw.match(/^versionCode=(\d+)$/m)?.[1]);
  const updateUrl = propRaw.match(/^updateJson=(.+)$/m)?.[1];
  assert.ok(ver && Number.isInteger(code) && code > 0);
  assert.equal(updateUrl, 'https://raw.githubusercontent.com/qimaoww/PJX110-PPS-KSU/main/update.json');

  const upd = JSON.parse(fs.readFileSync(`${root}/update.json`, 'utf8'));
  assert.equal(upd.version, ver);
  assert.equal(upd.versionCode, code);
  assert.equal(typeof upd.versionCode, 'number');
  assert.equal(upd.zipUrl, `https://github.com/qimaoww/PJX110-PPS-KSU/releases/download/${ver}/PJX110-PPS-KSU-${ver}.zip`);
  assert.equal(upd.changelog, 'https://raw.githubusercontent.com/qimaoww/PJX110-PPS-KSU/main/changelog.md');
});
