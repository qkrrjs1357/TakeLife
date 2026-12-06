#!/usr/bin/env node
// TL 정리 background runner.
// Opens Google Photos in a hidden (headless) Chrome that uses its own profile, injects the same core the
// extension uses, follows its progress, and reports the result as a macOS notification. Started by TakeLife
// (구글포토 정리: 지금 정리 / 매시간 / 정한 시각).
'use strict';
const fs = require('fs');
const path = require('path');
const { execFile, execFileSync } = require('child_process');

const APP = process.env.TL_HOME || __dirname;
const PROFILE = path.join(APP, 'chrome-profile');
const LOGS = path.join(APP, 'logs');
const LOCK = path.join(APP, 'run.lock');
const RA_URL = process.env.TL_URL || 'https://photos.google.com/search/_tra_?hl=ko';
const MAX_MS = 4 * 3600 * 1000;           // give up after 4 hours
const MAX_INJECT = 8;                      // re-inject after page reloads at most this often
const CHROME = '/Applications/Google Chrome.app';

fs.mkdirSync(LOGS, { recursive: true });
const stamp = () => new Date().toLocaleString('sv-SE', { timeZone: 'Asia/Seoul' });
const log = (...a) => console.log(stamp(), ...a);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// TakeLife passes TL_NOTIFY=0 and shows its own notifications (each one can be turned off in its settings)
const NOTIFY = process.env.TL_NOTIFY !== '0';
const notify = (title, msg) => !NOTIFY ? Promise.resolve() : new Promise((r) => {
  const esc = (x) => JSON.stringify(String(x));
  execFile('/usr/bin/osascript', ['-e', `display notification ${esc(msg)} with title ${esc(title)}`], () => r());
});
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };

async function main() {
  // one run at a time
  try {
    const pid = +fs.readFileSync(LOCK, 'utf8');
    if (pid && pid !== process.pid && alive(pid)) { log('another run is in progress (pid ' + pid + '), skipping'); return 0; }
  } catch (e) {}
  fs.writeFileSync(LOCK, String(process.pid));
  process.on('exit', () => { try { if (+fs.readFileSync(LOCK, 'utf8') === process.pid) fs.unlinkSync(LOCK); } catch (e) {} });

  // the login window (TL정리-로그인.command) uses the same profile; don't fight over it
  try {
    const target = fs.readlinkSync(path.join(PROFILE, 'SingletonLock'));
    const pid = +String(target).split('-').pop();
    if (pid && alive(pid)) { log('the login Chrome window is still open, skipping this run'); return 0; }
  } catch (e) {}

  if (!process.env.TL_EXEC && !fs.existsSync(CHROME)) { log('Google Chrome not found'); await notify('TL 정리', '구글 크롬이 설치돼 있어야 해요.'); return 1; }
  let major = '131';
  try { major = execFileSync('/usr/bin/defaults', ['read', CHROME + '/Contents/Info', 'CFBundleShortVersionString']).toString().trim().split('.')[0]; } catch (e) {}
  const UA = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${major}.0.0.0 Safari/537.36`;

  const core = fs.readFileSync(path.join(APP, 'core', 'tl-core.js'), 'utf8');
  const { chromium } = require('playwright-core');
  const ctx = await chromium.launchPersistentContext(PROFILE, {
    ...(process.env.TL_EXEC ? { executablePath: process.env.TL_EXEC } : { channel: 'chrome' }),
    headless: true,
    viewport: { width: 1440, height: 1000 },
    locale: 'ko-KR',
    userAgent: UA,
    args: ['--lang=ko-KR', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows', '--no-first-run', '--no-default-browser-check'],
    ignoreDefaultArgs: ['--enable-automation'],
  });
  const shot = async (page, name) => { try { await page.screenshot({ path: path.join(LOGS, name + '.png') }); } catch (e) {} };
  let code = 0;
  try {
    const page = ctx.pages()[0] || await ctx.newPage();
    page.on('dialog', (d) => d.dismiss().catch(() => {}));
    for (let a = 1; ; a++) {
      try { await page.goto(RA_URL, { waitUntil: 'domcontentloaded', timeout: 90000 }); break; }
      catch (e) { log('could not open Google Photos (try ' + a + '):', e.message.split('\n')[0]); if (a >= 3) throw new Error('구글포토에 연결하지 못했어요 (인터넷 확인). 다음 실행 때 다시 해요.'); await sleep(30000); }
    }
    await page.waitForTimeout(4000);
    const url = page.url();
    if (!process.env.TL_URL && !/^https:\/\/photos\.google\.com\/(u\/\d+\/)?search\//.test(url)) {
      log('not signed in (landed on ' + url.split('?')[0] + ')');
      await shot(page, 'login-needed');
      await notify('TL 정리: 로그인 필요', 'TakeLife 창의 구글포토 정리에서 "구글 로그인"을 눌러 한 번 로그인해 주세요.');
      return 2;
    }
    const ready = await page.waitForFunction(() => [...document.querySelectorAll('h2')].some((h) => /추가됨$/.test(h.innerText.trim())), null, { timeout: 90000 }).then(() => true).catch(() => false);
    if (!ready) { log('recently-added page did not load'); await shot(page, 'not-ready'); return 1; }

    const prefixes = 'window.__tlPhotoPrefix = ' + JSON.stringify(process.env.TL_PHOTO_PREFIX || '') + '; window.__tlVideoPrefix = ' + JSON.stringify(process.env.TL_VIDEO_PREFIX || '') + ';';
    const inject = () => page.evaluate('(() => {\n' + prefixes + '\n' + core + '\nwindow.__tlRunnerMode = true; window.__tlStatus = null; runTL(); return true; })()');
    let injected = 0, lastMsg = '', loggedScan = false, shotDebug = false;
    await inject(); injected++;
    log('started (core injected)');
    const t0 = Date.now();
    while (true) {
      await sleep(4000);
      if (Date.now() - t0 > MAX_MS) { log('timed out'); await shot(page, 'timeout'); await notify('TL 정리', '4시간 안에 끝나지 않아서 멈췄어요. 다음 실행 때 이어서 해요.'); code = 1; break; }
      let s;
      try {
        s = await page.evaluate(() => ({ running: !!window.__tlRunning, status: window.__tlStatus || null, msg: window.__tlMsg || '' }));
      } catch (e) {
        log('page is navigating…'); await page.waitForLoadState('domcontentloaded').catch(() => {}); continue;
      }
      if (!shotDebug) {
        const has = await page.evaluate(() => !!window.__tlDebug).catch(() => false);
        if (has) { shotDebug = true; await shot(page, 'viewer-' + Date.now()); }
      }
      if (s.msg && s.msg !== lastMsg) { log(s.msg.replace(/\s+/g, ' ')); lastMsg = s.msg; }
      if (!loggedScan) {
        const info = await page.evaluate(() => (window.__tlScanEnd && window.__tlCandInfo) ? { end: window.__tlScanEnd, cands: window.__tlCandInfo } : null).catch(() => null);
        if (info) { loggedScan = true; log('scan:', JSON.stringify(info.end), 'candidates:', JSON.stringify(info.cands)); }
      }
      const st = s.status && s.status.state;
      if (st === 'done') {
        log('done:', s.status.what, '->', (s.status.albums || []).join(', '));
        log('result: ' + JSON.stringify({ state: 'done', photos: s.status.photos || 0, videos: s.status.videos || 0, albums: s.status.albums || [] }));
        await notify('TL 정리 완료', `${s.status.what}을 ${(s.status.albums || []).join(', ')} 앨범에 넣고 보관했어요.`);
        break;
      }
      if (st === 'nothing') { log('nothing to do'); log('result: ' + JSON.stringify({ state: 'nothing', photos: 0, videos: 0, albums: [] })); break; }
      if (st === 'fail') {
        log('failed:', s.status.msg); await shot(page, 'fail-' + Date.now());
        const dbg = await page.evaluate(() => window.__tlDebug || null).catch(() => null);
        if (dbg) log('debug:', JSON.stringify(dbg));
        await notify('TL 정리 오류', s.status.msg); code = 1; break;
      }
      if (!s.running) {
        // the page reloaded in the middle (or the script ended without a status): start it again; it resumes from where it was
        if (injected >= MAX_INJECT) { log('stopped after too many restarts'); await shot(page, 'restarts'); await notify('TL 정리 오류', '구글포토 페이지가 계속 다시 열려서 멈췄어요. 다음 실행 때 다시 해요.'); code = 1; break; }
        await page.waitForLoadState('domcontentloaded').catch(() => {});
        await page.waitForFunction(() => [...document.querySelectorAll('h2')].some((h) => /추가됨$/.test(h.innerText.trim())), null, { timeout: 60000 }).catch(() => {});
        await page.waitForTimeout(2000);
        try { await inject(); injected++; log('re-injected (' + injected + ')'); } catch (e) { log('inject failed:', e.message.split('\n')[0]); }
      }
    }
  } finally {
    await ctx.close().catch(() => {});
  }
  return code;
}

main().then((c) => process.exit(c || 0)).catch(async (e) => {
  log('crash:', e && e.stack || e);
  await notify('TL 정리 오류', String(e && e.message || e).slice(0, 180));
  process.exit(1);
});
