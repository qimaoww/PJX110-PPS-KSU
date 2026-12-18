import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';

const root = path.resolve(import.meta.dirname, '..', '..');
const firmwares = JSON.parse(fs.readFileSync(path.join(root, 'FIRMWARES.json'), 'utf8'));
const profilesRaw = fs.readFileSync(path.join(root, 'ko', 'zeroflash_profiles.tsv'), 'utf8');
const koRaw = fs.readFileSync(path.join(root, 'ko', 'pjx110_pps_runtime.ko'));
const ctrlRaw = fs.readFileSync(path.join(root, 'bin', 'zeroflash_control.sh'), 'utf8');

function sha256(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

function parseProfiles(text) {
  return text
    .split('\n')
    .map(l => l.trim())
    .filter(l => l && !l.startsWith('#'))
    .map(line => {
      const parts = line.split('|');
      assert.equal(parts.length, 17, `Expected 17 columns in: ${line}`);
      const [
        koSha, family, firmware, tested, kminor,
        cpaCurr, cpaDis, cpaDef, cpaRdy, cpaSup, cpaXdef, cpaPrio, cpaStride, cpaLock,
        vcLock, ppsOstrat, ppsFo,
      ] = parts;
      return {
        koSha, family, firmware,
        tested: Number(tested),
        kminor,
        cpaCurr: Number(cpaCurr),
        cpaDis: Number(cpaDis),
        cpaDef: Number(cpaDef),
        cpaRdy: Number(cpaRdy),
        cpaSup: Number(cpaSup),
        cpaXdef: Number(cpaXdef),
        cpaPrio: Number(cpaPrio),
        cpaStride: Number(cpaStride),
        cpaLock: Number(cpaLock),
        vcLock: Number(vcLock),
        ppsOstrat: Number(ppsOstrat),
        ppsFo: Number(ppsFo),
      };
    });
}

test('zeroflash_profiles.tsv covers all 21 FIRMWARES.json entries 1-to-1', () => {
  assert.equal(profilesRaw.includes('\r'), false, 'zeroflash_profiles.tsv must use LF line endings');
  const rows = parseProfiles(profilesRaw);
  assert.equal(rows.length, firmwares.length);
  assert.equal(rows.length, 21);

  const byFam = new Map(rows.map(r => [r.family, r]));
  assert.equal(byFam.size, 21, 'families must be unique');

  for (const fw of firmwares) {
    const row = byFam.get(fw.family);
    assert.ok(row, `Missing zeroflash profile for ${fw.family} (${fw.firmware})`);
    assert.equal(row.firmware, fw.firmware);
    assert.equal(row.tested, fw.hardware_tested ? 1 : 0);
    assert.match(row.koSha, /^[0-9a-f]{64}$/);
    assert.match(row.kminor, /^6\.1\.(75|118|141|157)$/);
  }
});

test('all 21 zeroflash struct offsets satisfy in-kernel validation bounds', () => {
  const rows = parseProfiles(profilesRaw);
  const bySha = new Map();

  for (const r of rows) {
    assert.ok(r.cpaStride === 12 || r.cpaStride === 16, `${r.family}: stride`);
    assert.equal(r.cpaDis, r.cpaCurr + 8, `${r.family}: cpaDis`);
    assert.equal(r.cpaDef, r.cpaCurr + 16, `${r.family}: cpaDef`);
    assert.equal(r.cpaRdy, r.cpaCurr + 24, `${r.family}: cpaRdy`);
    assert.equal(r.cpaSup, r.cpaCurr + 32, `${r.family}: cpaSup`);
    assert.equal(r.cpaXdef, 0, `${r.family}: cpaXdef must be 0 (not_ready_protocol_type must never be checked or mutated)`);
    assert.ok(r.cpaPrio >= r.cpaSup + 4 && r.cpaPrio <= 0x800 && r.cpaPrio % 4 === 0, `${r.family}: prio`);
    assert.ok(r.cpaLock >= r.cpaPrio + 6 * r.cpaStride && r.cpaLock <= 0x900 && r.cpaLock % 8 === 0, `${r.family}: lock`);
    assert.ok(r.vcLock === 0 || (r.vcLock >= 0x40 && r.vcLock <= 0x200 && r.vcLock % 8 === 0), `${r.family}: vcLock`);
    assert.ok(r.ppsOstrat >= 0x400 && r.ppsOstrat <= 0x1000 && r.ppsOstrat % 8 === 0, `${r.family}: ppsOstrat`);
    assert.ok(r.ppsFo >= 0x500 && r.ppsFo <= 0x1400 && r.ppsFo % 4 === 0, `${r.family}: ppsFo`);

    // ColorOS 15 invariants vs ColorOS 16/17 invariants
    if (r.family.startsWith('15_')) {
      assert.equal(r.cpaStride, 12, `${r.family}: C15 stride must be 12`);
      assert.equal(r.vcLock, 0, `${r.family}: C15 virtual_cp has no mutex`);
    } else {
      assert.equal(r.cpaStride, 16, `${r.family}: C16/17 stride must be 16`);
      assert.equal(r.vcLock, 192, `${r.family}: C16/17 virtual_cp mutex at 0xc0`);
    }

    // Shared driver SHA (e.g. 16_500 & 16_501) must have identical offsets
    if (bySha.has(r.koSha)) {
      const prev = bySha.get(r.koSha);
      for (const k of ['kminor', 'cpaCurr', 'cpaDis', 'cpaDef', 'cpaRdy', 'cpaSup', 'cpaXdef', 'cpaPrio', 'cpaStride', 'cpaLock', 'vcLock', 'ppsOstrat', 'ppsFo']) {
        assert.equal(r[k], prev[k], `Shared driver SHA ${r.koSha} differs on ${k}`);
      }
    } else {
      bySha.set(r.koSha, r);
    }
  }
});

test('zeroflash_control.sh embeds exact SHA256 hashes of ko and zeroflash_profiles.tsv', () => {
  assert.equal(ctrlRaw.includes('\r'), false, 'zeroflash_control.sh must use LF line endings');
  const koSha = sha256(koRaw);
  const profSha = sha256(Buffer.from(profilesRaw, 'utf8'));
  assert.ok(ctrlRaw.includes(`ZF_EXPECTED_KO_SHA="${koSha}"`), `Expected ZF_EXPECTED_KO_SHA=${koSha}`);
  assert.ok(ctrlRaw.includes(`ZF_EXPECTED_PROFILES_SHA="${profSha}"`), `Expected ZF_EXPECTED_PROFILES_SHA=${profSha}`);
});
