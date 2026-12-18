import test from 'node:test';
import assert from 'node:assert/strict';
import {zeroflashState, zeroflashProfileLabel, zeroflashBoostLabel} from '../../webroot/zeroflash.js';

test('zeroflashState parses ready, active 55W + balanced/turbo boost, and stock states', () => {
  const ready = zeroflashState({
    schema: '1', state: 'ok', loaded: '0', active_profile: '0',
    configured_profile: '0', boot_apply: '0', configured_pps_first: '0',
    configured_boost: '0', config_valid: '1', can_set: '1', fused: '0',
  });
  assert.equal(ready.valid, true);
  assert.equal(ready.ok, true);
  assert.equal(ready.loaded, false);
  assert.equal(ready.activeProfile, '0');
  assert.equal(ready.boost, false);
  assert.equal(ready.boostLevel, '0');
  assert.equal(ready.canSet, true);
  assert.equal(zeroflashProfileLabel(ready.activeProfile, ready.loaded, ready.boostLevel), '就绪');
  assert.equal(zeroflashBoostLabel(ready.boostLevel), '关闭');

  const boosted = zeroflashState({
    schema: '1', state: 'ok', loaded: '1', active_profile: '55',
    active_pps_first: '1', active_boost: '1', pps_full_vbat: '4575',
    vc_max_curr: '5000', configured_profile: '55', boot_apply: '1',
    configured_pps_first: '1', configured_boost: '1', config_valid: '1',
    can_set: '1', fused: '0',
  });
  assert.equal(boosted.activeProfile, '55');
  assert.equal(boosted.boost, true);
  assert.equal(boosted.boostLevel, '1');
  assert.equal(boosted.ppsFirst, true);
  assert.equal(boosted.bootApply, true);
  assert.equal(boosted.fullVbat, '4575');
  assert.equal(zeroflashProfileLabel(boosted.activeProfile, boosted.loaded, boosted.boostLevel), '55W · 均衡');
  assert.equal(zeroflashBoostLabel(boosted.boostLevel), '均衡加速');

  const turbo = zeroflashState({
    schema: '1', state: 'ok', loaded: '1', active_profile: '55',
    active_pps_first: '0', active_boost: '2', pps_full_vbat: '4575',
    vc_max_curr: '5000', configured_profile: '55', boot_apply: '1',
    configured_pps_first: '0', configured_boost: '2', config_valid: '1',
    can_set: '1', fused: '0',
  });
  assert.equal(turbo.activeProfile, '55');
  assert.equal(turbo.boost, true);
  assert.equal(turbo.boostLevel, '2');
  assert.equal(zeroflashProfileLabel(turbo.activeProfile, turbo.loaded, turbo.boostLevel), '55W · 极速');
  assert.equal(zeroflashBoostLabel(turbo.boostLevel), '极速');

  const hotStopped = zeroflashState({
    schema: '1', state: 'ok', loaded: '1', active_profile: '0',
    active_boost: '2', configured_profile: '0', boot_apply: '1',
    config_valid: '1', can_set: '1',
  });
  assert.equal(hotStopped.activeProfile, '0');
  assert.equal(hotStopped.boost, false);
  assert.equal(hotStopped.boostLevel, '0');
  assert.equal(hotStopped.bootApply, false);
  assert.equal(zeroflashProfileLabel(hotStopped.activeProfile, hotStopped.loaded, hotStopped.boostLevel), '已热停用');
});

test('zeroflashState enforces DTBO mutual exclusion, incompatibility, and fuse states', () => {
  const dtbo = zeroflashState({schema: '1', state: 'dtbo_active', can_set: '0', message: 'DTBO active'});
  assert.equal(dtbo.valid, true);
  assert.equal(dtbo.dtboActive, true);
  assert.equal(dtbo.ok, false);
  assert.equal(dtbo.canSet, false);

  const incompat = zeroflashState({schema: '1', state: 'incompatible', can_set: '0', message: 'Wrong kernel'});
  assert.equal(incompat.valid, true);
  assert.equal(incompat.incompatible, true);
  assert.equal(incompat.canSet, false);

  const fused = zeroflashState({
    schema: '1', state: 'ok', loaded: '0', active_profile: '0',
    configured_profile: '55', boot_apply: '0', config_valid: '1',
    can_set: '1', fused: '1',
  });
  assert.equal(fused.fused, true);
  assert.equal(fused.canSet, true);
});
