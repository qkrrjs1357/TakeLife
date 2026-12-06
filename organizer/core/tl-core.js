// TL 정리 core — runs inside photos.google.com. Shared by the Chrome extension and the background runner.
const runTL = async () => {
  'use strict';
  const VERSION = '2.1.2';
  const RUNNER = !!window.__tlRunnerMode; // true when driven by the background runner (no buttons, report status)
  const LIMIT = 20000; // Google Photos album limit
  const BATCH = 500;            // Google Photos selects at most 500 at a time
  const RA_URL = 'https://photos.google.com/search/_tra_';
  // TakeLife files are named takelife_YYYYMMDD_HHMMSS.jpg
  const NAME_RE = /^takelife_/i;
  // categories by file name: TakeLife photos -> TL / TL_YYMMDD albums, time-lapse videos -> TL_Time-lapse_YYMMDD albums
  // file-name prefixes come from TakeLife's settings when it starts the run (defaults: takelife_ / TL_Time-lapse_)
  const esc = (x) => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const PHOTO_P = (window.__tlPhotoPrefix || 'takelife_').trim();
  const VIDEO_P = (window.__tlVideoPrefix || 'TL_Time-lapse_').trim();
  const CATS = [
    // time-lapse first: TL_Time-lapse_*.mp4, and older takelife_*timelapse*.mp4 files
    { key: 'video', re: new RegExp('^(' + esc(VIDEO_P) + '.*|.*time-?lapse.*)\\.(mp4|mov|m4v)$', 'i'), label: '타임랩스 영상', base: 'TL_Time-lapse', family: /^TL_Time-lapse_\d{6}(_\d+)?$/ },
    { key: 'photo', re: new RegExp('^' + esc(PHOTO_P) + '.*\\.(jpe?g|png|heic|heif|webp)$', 'i'), label: 'TakeLife 사진', base: 'TL', family: /^TL(_\d{6}(_\d+)?)?$/ },
  ];
  const catOf = (name) => (CATS.find(c => c.re.test(name || '')) || {}).key || null;
  // thumbnail sizes (at =w800-h800) already confirmed as TakeLife by file name; learned over time
  const SIZE_KEY = 'tlKnownSizes';
  const lsGet = (k, d) => { try { return JSON.parse(localStorage.getItem(k)) || d; } catch (e) { return d; } };
  const lsSet = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) {} };
  const STATE_KEY = 'tlOrganizerState';

  if (window.__tlRunning) { alert('TL 정리가 이미 실행 중이에요.'); return; }
  if (location.host !== 'photos.google.com') { location.href = RA_URL; return; }

  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const vis = e => e && e.getClientRects().length > 0;
  const $$ = s => [...document.querySelectorAll(s)];
  let stopped = false;
  const waitFor = async (fn, ms = 10000, step = 150) => { const t = Date.now(); while (Date.now() - t < ms) { if (stopped) throw new Error('중지했어요. 다시 누르면 이어서 해요.'); const v = fn(); if (v) return v; await sleep(step); } return null; };
  const press = el => { for (const t of ['mousedown', 'mouseup', 'click']) el.dispatchEvent(new MouseEvent(t, { bubbles: true, cancelable: true, view: window })); };
  const saveState = s => sessionStorage.setItem(STATE_KEY, JSON.stringify(s));
  const loadState = () => { try { return JSON.parse(sessionStorage.getItem(STATE_KEY)); } catch (e) { return null; } };
  const clearState = () => sessionStorage.removeItem(STATE_KEY);

  // ---------- UI ----------
  let panel = document.getElementById('tl-panel');
  if (panel) panel.remove();
  panel = document.createElement('div');
  panel.id = 'tl-panel';
  panel.style.cssText = 'position:fixed;top:16px;right:16px;z-index:2147483647;width:340px;background:#1f1f1f;color:#e3e3e3;border:1px solid #444;border-radius:14px;padding:16px;font:14px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;box-shadow:0 8px 30px rgba(0,0,0,.5)';
  const mk = (tag, css, text) => { const e = document.createElement(tag); if (css) e.style.cssText = css; if (text != null) e.textContent = text; return e; };
  const head = mk('div', 'font-weight:700;font-size:15px;margin-bottom:8px', 'TL 정리 ');
  head.appendChild(mk('span', 'opacity:.5;font-weight:400', 'v' + VERSION));
  const msgEl = mk('div'), btnEl = mk('div', 'margin-top:12px;display:flex;gap:8px');
  panel.append(head, msgEl, btnEl);
  document.body.appendChild(panel);
  // say(text) or say([line, line, ...]) — lines may be strings or DOM nodes
  const say = (content) => {
    msgEl.replaceChildren();
    for (const line of [].concat(content)) {
      if (line instanceof Node) msgEl.appendChild(line);
      else msgEl.appendChild(mk('div', null, line));
    }
    window.__tlMsg = msgEl.innerText;
  };
  const setStatus = (st) => { window.__tlStatus = Object.assign({ t: Date.now() }, st); };
  const buttons = (list) => new Promise(res => {
    btnEl.replaceChildren();
    for (const [label, val, primary] of list) {
      const b = document.createElement('button');
      b.textContent = label;
      b.style.cssText = 'flex:1;padding:8px 10px;border-radius:8px;border:0;cursor:pointer;font:inherit;' + (primary ? 'background:#a8c7fa;color:#062e6f;font-weight:600' : 'background:#333;color:#e3e3e3');
      b.onclick = () => { btnEl.replaceChildren(); res(val); };
      btnEl.appendChild(b);
    }
  });
  const fail = async (text, state = 'fail') => {
    say((state === 'fail' ? '⚠️ ' : '') + text);
    setStatus({ state, msg: text });
    window.__tlRunning = false;
    if (RUNNER) return;
    await buttons([['닫기', 0]]); panel.remove();
  };

  window.__tlRunning = true;
  setStatus({ state: 'running' });
  try {
    // ---------- page helpers ----------
    const scroller = () => $$('*').filter(e => vis(e) && e.scrollHeight > e.clientHeight + 200 && /auto|scroll/.test(getComputedStyle(e).overflowY)).sort((a, b) => b.scrollHeight - a.scrollHeight)[0] || document.scrollingElement;
    const isRecentPage = () => $$('h2').filter(vis).some(h => /추가됨$/.test(h.innerText.trim()));
    const boxes = () => $$('[role=checkbox]').filter(c => /^(사진|동영상)/.test(c.getAttribute('aria-label') || '') && vis(c.parentElement)).map(cb => {
      const box = cb.parentElement;
      const m = (box.getAttribute('jslog') || '').match(/8:([\w-]+)/);
      return { cb, box, id: m ? m[1] : cb.getAttribute('aria-label'), label: cb.getAttribute('aria-label') };
    });
    // Google Photos stops drawing photos when its window is hidden/covered. Wait (and say so) until it draws again.
    const ensureDrawing = async () => {
      if (boxes().length > 0) return;
      if (await waitFor(() => boxes().length > 0, 4000, 100)) return;
      say('⏸ 구글포토 창이 화면에 안 보여서 멈춰 있어요. 창이 보이게 하면 바로 이어서 해요.');
      const t0 = Date.now();
      while (!boxes().length) {
        if (stopped) throw new Error('중지했어요. 다시 누르면 이어서 해요.');
        if (RUNNER && Date.now() - t0 > 120000) throw new Error('구글포토 화면이 2분 넘게 그려지지 않아요.');
        await sleep(1000);
      }
      say('다시 진행할게요…');
      await sleep(800);
    };
    const fastCount = () => {
      const e = $$('div,span').filter(x => x.children.length === 0 && /^\d[\d,]*장 선택함$/.test(x.textContent.trim())).find(vis);
      return e ? +e.textContent.match(/\d[\d,]*/)[0].replace(/,/g, '') : 0;
    };
    const selectedCount = () => ($$('[aria-label="선택취소"]').some(vis) ? fastCount() : 0);
    const clearSelection = async () => {
      const x = $$('[aria-label="선택취소"]').find(vis);
      if (x) { x.click(); await waitFor(() => selectedCount() === 0 && !$$('[role=checkbox][aria-checked=true]').length, 3000); await sleep(300); }
    };

    const gotoRecent = async () => {
      if (isRecentPage()) return true;
      const link = $$('a[href*="search/"]').find(x => /최근 추가/.test(x.getAttribute('aria-label') || x.textContent));
      if (link) {
        say('최근 추가된 사진 화면으로 이동 중…');
        link.click();
        if (await waitFor(() => isRecentPage() && boxes().length > 0, 20000)) { await sleep(1000); return true; }
      }
      sessionStorage.setItem('tlAutoRun', '1'); setStatus({ state: 'reloading' });
      location.href = RA_URL;
      return false;
    };

    // ---------- read file names in the photo viewer ----------
    const fileName = () => {
      const m = $$('div,span').filter(e => e.children.length === 0 && vis(e) && /\.(jpe?g|png|heic|heif|webp|gif|dng|mp4|mov)$/i.test(e.textContent.trim())).map(e => e.textContent.trim());
      return m[m.length - 1] || null;
    };
    const curId = () => (location.pathname.match(/photo\/([\w-]+)/) || [])[1];
    // open one photo, read its file name from the info panel, come back
    let lastName = null;
    // find a photo tile again: around where it was seen, then sweeping outwards (layout can shift while thumbnails load)
    // where each photo tile actually is (its offset inside the scrolling list), refreshed whenever it is seen,
    // because the list shifts as photos load or get archived
    const posOf = new Map();
    const notePositions = (sc) => {
      const top0 = sc.getBoundingClientRect().top;
      for (const b of boxes()) posOf.set(b.id, Math.round(sc.scrollTop + b.box.getBoundingClientRect().top - top0));
    };
    const findTile = async (id, pos) => {
      let b = boxes().find(x => x.id === id);
      if (b) return b;
      const sc = scroller();
      const step = Math.max(300, sc.clientHeight * 0.7);
      const base = posOf.has(id) ? posOf.get(id) : pos;
      // 1) around the last known position
      for (let k = 0; k <= 12; k++) {
        const off = (k % 2 ? 1 : -1) * Math.ceil(k / 2) * step;
        sc.scrollTop = Math.max(0, base - 200 + off);
        await ensureDrawing();
        b = await waitFor(() => boxes().find(x => x.id === id), k === 0 ? 3000 : 1000, 60);
        notePositions(sc);
        if (b) return b;
      }
      // 2) sweep the whole list from the top, remembering every position on the way
      sc.scrollTop = 0; await sleep(600);
      let last = -1;
      while (true) {
        await ensureDrawing();
        notePositions(sc);
        b = boxes().find(x => x.id === id);
        if (b) return b;
        sc.scrollTop += Math.max(300, sc.clientHeight * 0.8);
        await sleep(250);
        if (sc.scrollTop === last) return null;
        last = sc.scrollTop;
      }
    };
    const readOne = async (id, pos) => {
      window.__tlReadWhy = '';
      const box = await findTile(id, pos);
      if (!box) { window.__tlReadWhy = '목록에서 사진을 다시 찾지 못함'; return ''; }
      box.box.querySelector('a').click();
      if (!(await waitFor(() => curId() === id, 10000, 50))) { window.__tlReadWhy = '사진 보기가 열리지 않음'; if (curId()) history.back(); return ''; }
      const nameNow = () => { const f = fileName(); return f && f !== lastName ? f : null; };
      const infoOpen = () => !!$$('[aria-label="정보 닫기"]').find(vis);
      let nm = await waitFor(nameNow, 2500, 50);
      for (let t = 0; !nm && t < 3; t++) {
        // make sure the info panel is open (the click sometimes doesn't take while the viewer is still loading)
        if (!infoOpen()) {
          const ib = $$('[aria-label="정보 열기"]').find(vis);
          if (ib) { press(ib); await waitFor(infoOpen, 4000, 100); }
        }
        nm = await waitFor(nameNow, infoOpen() ? 6000 : 1500, 50);
      }
      // info panel open but no file name at all (e.g. a photo shared from a partner account): it is not a TakeLife file
      if (!nm && infoOpen() && !fileName()) nm = '#no-file-name';
      if (!nm) {
        window.__tlReadWhy = '정보 창에 파일 이름이 안 나옴';
        // debug snapshot for the log: what the viewer shows
        const leaves = $$('div,span').filter(e => e.children.length === 0 && vis(e)).map(e => e.textContent.trim()).filter(t => t && t.length < 120);
        window.__tlDebug = { url: location.pathname.slice(-40), infoOpen: !!$$('[aria-label="정보 닫기"]').find(vis), infoBtn: !!$$('[aria-label="정보 열기"]').find(vis), lastName, texts: leaves.slice(-40) };
        if (RUNNER) await sleep(5000); // let the runner take a screenshot of the viewer
      }
      else lastName = nm;
      history.back();
      await waitFor(() => !curId() && isRecentPage() && boxes().length > 0, 15000, 60);
      await sleep(300);
      return nm || '';
    };

    // A photo always has a file name. An empty read means the viewer didn't load (window hidden, screen off, slow network):
    // retry, and if it still fails stop with an error instead of treating the photo as "not TakeLife".
    const readName = async (id, pos) => {
      for (let t = 0; t < 3; t++) {
        const nm = await readOne(id, pos);
        if (nm) return nm;
        await sleep(1500 * (t + 1));
      }
      throw new Error('사진 파일 이름을 읽지 못했어요 (' + (window.__tlReadWhy || '원인 모름') + '). 다음 실행 때 이어서 해요.');
    };

    // ---------- scan ----------
    const scan = async () => {
      const sc = scroller();
      sc.scrollTop = 0; await sleep(800);
      const seen = new Map(); // id -> {label, url, top}
      let last = -1, stale = false, curGroup = null, stuck = 0;
      for (let i = 0; i < 5000 && !stale; i++) {
        if (stopped) throw new Error('중지했어요.');
        // only look at photos added today or yesterday
        const old = $$('h2').filter(vis).find(h => { const t = h.innerText.trim(); return /추가됨$/.test(t) && !/^(오늘|어제|[월화수목금토일]요일) 추가됨$/.test(t); });
        const oldTop = old ? old.getBoundingClientRect().top : Infinity;
        const heads = $$('h2').filter(vis).map(h => ({ t: h.innerText.trim(), top: h.getBoundingClientRect().top })).filter(h => /^(오늘|어제|[월화수목금토일]요일) 추가됨$/.test(h.t)).sort((a, b) => a.top - b.top);
        for (const b of boxes()) {
          const top = b.box.getBoundingClientRect().top;
          if (top >= oldTop) continue;
          let g = curGroup;
          for (const h of heads) if (h.top <= top) g = h.t.split(' ')[0];
          const u = b.box.querySelector('[data-latest-bg]')?.getAttribute('data-latest-bg');
          const prev = seen.get(b.id);
          if (!prev) seen.set(b.id, { label: b.label, url: u, pos: sc.scrollTop, group: g });
          else { if (!prev.url && u) prev.url = u; if (prev.label !== b.label && /^(사진|동영상)/.test(b.label)) prev.label = b.label; }
        }
        const lastHead = heads.filter(h => h.top < sc.clientHeight).pop();
        if (lastHead) curGroup = lastHead.t.split(' ')[0];
        if (old && oldTop < sc.clientHeight) stale = true;
        say('최근 추가된 사진 확인 중… ' + seen.size + '장');
        sc.scrollTop += Math.max(400, sc.clientHeight * 0.8);
        await sleep(250);
        if (sc.scrollTop === last) {
          const atBottom = sc.scrollTop + sc.clientHeight >= sc.scrollHeight - 10;
          if (atBottom) {
            // bottom of what is loaded so far: give Google Photos time to load more before calling it the end
            const h = sc.scrollHeight;
            let grew = await waitFor(() => sc.scrollHeight > h + 50, 10000, 250);
            for (let n = 0; !grew && n < 3; n++) {
              // nudge the lazy loader: scroll up a little and back to the bottom
              sc.scrollTop = Math.max(0, sc.scrollTop - 3000); await sleep(800);
              sc.scrollTop = sc.scrollHeight; await sleep(400);
              grew = await waitFor(() => sc.scrollHeight > h + 50, 8000, 250);
            }
            if (!grew) break;
          } else {
            // scrolling didn't move although there is more below (page busy re-laying out): wait and try again
            if (++stuck > 20) break;
            await sleep(1000);
            continue;
          }
        }
        stuck = 0;
        last = sc.scrollTop;
        if (sc.scrollTop + sc.clientHeight < sc.scrollHeight - 50) await ensureDrawing();
      }
      window.__tlScanEnd = { seen: seen.size, stale, scrollTop: Math.round(sc.scrollTop), scrollHeight: sc.scrollHeight };
      // every not-yet-archived photo/video is a candidate, also ones whose thumbnail hadn't loaded during the scan
      const cands = [...seen].filter(([, v]) => !/보관처리됨/.test(v.label) && /^(사진|동영상)/.test(v.label));
      // 1) thumbnail size of every candidate (fast, in parallel)
      let done = 0;
      const sizeOf = async ([, v]) => {
        if (!v.url) { v.size = '?'; done++; return; }
        const img = new Image();
        img.src = v.url.replace(/=w\d+-h\d+/, '=w800-h800');
        try { await img.decode(); v.size = img.naturalWidth + 'x' + img.naturalHeight; } catch (e) { v.size = '?'; }
        done++; if (done % 50 === 0) say('사진 크기 확인 중… ' + done + ' / ' + cands.length);
      };
      for (let i = 0; i < cands.length; i += 16) await Promise.all(cands.slice(i, i + 16).map(sizeOf));
      // summary for the log: how many candidates per kind/size
      window.__tlCandInfo = (() => { const m = {}; for (const [, v] of cands) { const k = (/^동영상/.test(v.label) ? 'video ' : 'photo ') + v.size; m[k] = (m[k] || 0) + 1; } return m; })();
      // 2) group by size and check up to 3 photos per size by file name (first, middle, last).
      //    All TakeLife -> take the whole group. Mixed (or a once-TakeLife size now failing) -> check every photo of that size.
      const known = new Set(lsGet(SIZE_KEY, ['p561x800', 'p800x767']).map(k => /^[pv]/.test(k) ? k : 'p' + k));
      const found = [];
      const bySize = new Map();
      for (const c of cands) { const key = (/^동영상/.test(c[1].label) ? 'v' : 'p') + c[1].size; c[1].size = key; if (!bySize.has(key)) bySize.set(key, []); bySize.get(key).push(c); }
      const pick = (list) => [...new Set([0, Math.floor((list.length - 1) / 2), list.length - 1])].map(i => list[i]);
      const plan = [...bySize].map(([size, list]) => ({ size, list, wasKnown: known.has(size), sample: pick(list) }));
      const toCheck = plan.reduce((n, p) => n + p.sample.length, 0);
      let checked = 0;
      for (const { size, list, sample, wasKnown } of plan) {
        const results = [];
        for (const c of sample) {
          checked++; say('파일 이름 확인 중… ' + checked + ' / ' + toCheck + ' (크기별 샘플)');
          results.push(catOf(await readName(c[0], c[1].pos)));
        }
        // unknown size (thumbnail didn't load): never judge by samples, check each one
        const same = !/\?$/.test(size) && results.every(r => r && r === results[0]);
        if (same) { known.add(size); for (const c of list) found.push({ id: c[0], pos: c[1].pos, group: c[1].group, cat: results[0] }); }
        else if (results.some(Boolean) || wasKnown || /\?$/.test(size)) {
          let k = 0;
          for (const c of list) {
            k++; say('같은 크기에 다른 사진이 섞여 있어서 한 장씩 확인 중… ' + k + ' / ' + list.length);
            const cat = catOf(await readName(c[0], c[1].pos));
            if (cat) found.push({ id: c[0], pos: c[1].pos, group: c[1].group, cat });
          }
        } else known.delete(size);
      }
      lsSet(SIZE_KEY, [...known]);
      found.sort((a, b) => (a.cat === b.cat ? 0 : a.cat === 'photo' ? -1 : 1) || a.pos - b.pos);
      const scope = [...seen].map(([id, v]) => ({ id, pos: v.pos, group: v.group }));
      return { found, scanned: seen.size, scope };
    };

    // ---------- selection ----------
    const selectOneByOne = async (items) => {
      await clearSelection();
      const sc = scroller();
      const findBox = id => boxes().find(x => x.id === id);
      let n = 0;
      for (const it of items) {
        if (stopped) throw new Error('중지했어요. 다시 누르면 이어서 해요.');
        const b = findBox(it.id) || await findTile(it.id, it.pos);
        if (!b) continue;
        if (b.cb.getAttribute('aria-checked') !== 'true') {
          b.cb.click();
          if (!(await waitFor(() => b.cb.getAttribute('aria-checked') === 'true', 1500, 30))) continue;
        }
        n++;
        if (n % 10 === 0 || n === items.length) say('사진 선택 중… ' + n + ' / ' + items.length);
      }
      await waitFor(() => selectedCount() === n, 5000);
      return selectedCount();
    };
    // fast path: tick the day's "select all", untick everything that isn't ours, then verify item by item
    let scope = [];
    const findBoxNear = async (id, pos) => {
      return findTile(id, pos);
    };
    const setChecked = async (b, on) => {
      if ((b.cb.getAttribute('aria-checked') === 'true') === on) return true;
      b.cb.click();
      return !!(await waitFor(() => (b.cb.getAttribute('aria-checked') === 'true') === on, 1500, 30));
    };
    const selectByGroup = async (items, want, groups, extras) => {
      await clearSelection();
      const sc = scroller();
      for (const g of groups) {
        const first = scope.filter(x => x.group === g).sort((a, b) => a.pos - b.pos)[0];
        sc.scrollTop = Math.max(0, (first ? first.pos : 0) - 600);
        const label = g + '에 추가된 모든 사진 선택';
        let hdr = await waitFor(() => $$('[role=checkbox]').find(c => c.getAttribute('aria-label') === label && vis(c)), 3000, 60);
        if (!hdr) { sc.scrollTop = 0; hdr = await waitFor(() => $$('[role=checkbox]').find(c => c.getAttribute('aria-label') === label && vis(c)), 3000, 60); }
        if (!hdr) return -1;
        if (hdr.getAttribute('aria-checked') !== 'true') { hdr.click(); await waitFor(() => selectedCount() > 0, 5000, 60); }
      }
      let k = 0;
      for (const e of extras) {
        if (stopped) throw new Error('중지했어요. 다시 누르면 이어서 해요.');
        const b = await findBoxNear(e.id, e.pos);
        if (b) await setChecked(b, false);
        if (++k % 20 === 0) say('다른 사진 선택 빼는 중… ' + k + ' / ' + extras.length);
      }
      // verification sweep: every rendered photo must be ticked exactly when it is ours (also catches photos uploaded meanwhile)
      say('선택이 정확한지 확인 중…');
      sc.scrollTop = 0; await sleep(600);
      const maxPos = Math.max(0, ...scope.map(x => x.pos)) + sc.clientHeight * 2;
      const seenOk = new Set();
      let last = -1;
      while (true) {
        if (stopped) throw new Error('중지했어요. 다시 누르면 이어서 해요.');
        for (const b of boxes()) {
          const ok = await setChecked(b, want.has(b.id));
          if (!ok) return -1;
          if (want.has(b.id)) seenOk.add(b.id);
        }
        if (sc.scrollTop > maxPos) break;
        sc.scrollTop += Math.max(300, sc.clientHeight * 0.8);
        await sleep(200);
        if (sc.scrollTop === last) break;
        last = sc.scrollTop;
      }
      await waitFor(() => selectedCount() === want.size, 5000);
      return (seenOk.size === want.size && selectedCount() === want.size) ? want.size : -1;
    };
    const selectIds = async (items) => {
      const want = new Set(items.map(i => i.id));
      const groups = new Set(items.map(i => i.group).filter(Boolean));
      const extras = scope.filter(x => groups.has(x.group) && !want.has(x.id));
      if (groups.size && ((items.length >= 30 && extras.length < items.length * 0.5))) {
        const n = await selectByGroup(items, want, groups, extras);
        if (n === items.length) return n;
        say('빠른 선택이 확인을 통과하지 못해서 한 장씩 고를게요…');
      }
      return selectOneByOne(items);
    };
    const selectAll = async (items) => {
      for (let t = 0; t < 3; t++) {
        const n = await selectIds(items);
        if (n === items.length) return n;
        await sleep(1500);
      }
      return selectedCount();
    };

    // ---------- album dialog ----------
    const openAlbumDialog = async () => {
      const b = await waitFor(() => $$('[aria-label="새로 만들기 또는 앨범에 추가..."]').find(vis));
      if (!b) throw new Error('"앨범에 추가" 버튼을 찾지 못했어요.');
      b.click();
      const mi = await waitFor(() => $$('[role=menuitem]').filter(vis).find(m => m.innerText.trim() === '앨범'));
      if (!mi) throw new Error('"앨범" 메뉴를 찾지 못했어요.');
      press(mi);
      const ok = await waitFor(() => $$('[role=option]').filter(vis).find(o => /항목/.test(o.innerText)));
      if (!ok) throw new Error('앨범 목록이 열리지 않았어요.');
      await sleep(400);
      return $$('[role=option]').filter(vis).map(o => {
        const t = o.innerText.replace(/\s+/g, ' ').trim();
        const m = t.match(/^(.*?) 항목 ([\d,]+)개/);
        return { el: o, text: t, name: m ? m[1] : null, count: m ? +m[2].replace(/,/g, '') : null, isNew: /새 앨범/.test(t) && !m };
      });
    };
    const closeDialog = async () => { const c = $$('[aria-label="닫기"]').find(vis); if (c) { c.click(); await sleep(600); } };

    // ---------- archive ----------
    const archiveSelected = async (count) => {
      const more = $$('[aria-label="옵션 더보기"]').find(vis);
      if (!more) throw new Error('"옵션 더보기" 버튼을 찾지 못했어요.');
      more.click();
      const mi = await waitFor(() => $$('[role=menuitem]').filter(vis).find(m => /^보관(함|처리)/.test(m.innerText.trim()) && !/취소/.test(m.innerText)));
      if (!mi) throw new Error('"보관" 메뉴를 찾지 못했어요.');
      press(mi);
      const ok = await waitFor(() => { const m = document.body.innerText.match(/항목 ([\d,]+)개가 보관처리됨/); return selectedCount() === 0 && (m ? +m[1].replace(/,/g, '') === count : (count === 1 && /보관처리됨/.test(document.body.innerText))); }, 30000);
      if (!ok) throw new Error('보관 처리가 끝났는지 확인하지 못했어요.');
      await sleep(800);
    };

    // ---------- main ----------
    let state = loadState();
    if (state && (!state.phase || Date.now() - (state.t || 0) > 6 * 3600 * 1000)) { clearState(); state = null; }
    if (state) { say('하던 정리 작업을 이어서 할게요 (' + state.found.length + '장).'); scope = state.scope || []; }
    // stop button is always available while running
    if (!RUNNER) buttons([['중지', 1]]).then(() => { stopped = true; say('중지하는 중…'); });
    if (!(await gotoRecent())) return; // page will reload; user presses again

    if (!state) {
      say('최근 추가된 사진을 확인할게요…');
      await waitFor(() => boxes().length > 0, 15000);
      const { found, scanned, scope: sc0 } = await scan();
      scope = sc0;
      if (!found.length) { await fail('최근 일주일 동안 올라온 ' + scanned + '개 중에 정리할 파일(takelife_ 사진, TL_Time-lapse_ 영상)이 없어요.', 'nothing'); return; }

      // album capacity: need a selection to open the dialog
      if (!(await selectAll(found.slice(0, 1)))) throw new Error('사진 선택이 안 돼요. 다시 눌러 주세요.');
      const opts = await openAlbumDialog();
      await closeDialog(); await clearSelection();
      const names = new Set(opts.filter(o => o.name).map(o => o.name));
      const d = new Date();
      const ymd = String(d.getFullYear()).slice(2) + String(d.getMonth() + 1).padStart(2, '0') + String(d.getDate()).padStart(2, '0');
      const plan = []; // [{name, n, isNew}] in the same order as found (photos first, then videos)
      for (const cat of [...CATS].sort((a, b) => (a.key === 'photo' ? -1 : 1))) {
        let rest = found.filter(f => f.cat === cat.key).length;
        if (!rest) continue;
        const fam = opts.filter(o => o.name && cat.family.test(o.name));
        const cur = fam.filter(o => o.count < LIMIT).sort((a, b) => a.name < b.name ? 1 : -1)[0];
        if (cur) { const n = Math.min(rest, LIMIT - cur.count); if (n > 0) { plan.push({ name: cur.name, n, cat: cat.key }); rest -= n; } }
        let k = 1;
        while (rest > 0) {
          let name = cat.base + '_' + ymd + (k > 1 ? '_' + k : '');
          while (names.has(name)) { k++; name = cat.base + '_' + ymd + '_' + k; }
          names.add(name);
          const n = Math.min(rest, LIMIT);
          plan.push({ name, n, cat: cat.key, isNew: true }); rest -= n; k++;
        }
      }
      const batches = []; let idx = 0;
      for (const p of plan) for (let s = 0; s < p.n; s += BATCH) { const n = Math.min(BATCH, p.n - s); batches.push({ album: p.name, from: idx, n, added: false }); idx += n; }
      state = { phase: 'confirm', found, batches, archivedUpTo: 0, t: Date.now(), scope };

      const nPhoto = found.filter(f => f.cat === 'photo').length, nVideo = found.length - nPhoto;
      const what = [nPhoto ? 'TakeLife 사진 ' + nPhoto + '장' : '', nVideo ? '타임랩스 영상 ' + nVideo + '개' : ''].filter(Boolean).join(', ');
      state.what = what;
      say([mk('div', 'font-weight:600', what + '을 찾았어요. 바로 정리할게요.')]
        .concat(plan.map(p => '• ' + p.name + (p.isNew ? ' (새 앨범)' : '') + ' ← ' + p.n + (p.cat === 'video' ? '개' : '장')))
        .concat(['• 그다음 전부 보관']));
      await sleep(1500);
      state.phase = 'albums'; saveState(state);
    }

    // add to albums
    for (const b of state.batches) {
      if (b.added) continue;
      const items = state.found.slice(b.from, b.from + b.n);
      const n = await selectAll(items);
      if (n !== items.length) throw new Error('사진 ' + items.length + '장 중 ' + n + '장만 선택됐어요. 다시 눌러서 이어서 해 주세요.');
      say(b.album + ' 앨범에 ' + n + '장 넣는 중…');
      const opts = await openAlbumDialog();
      const target = opts.find(o => o.name === b.album);
      if (target) {
        press(target.el);
        await waitFor(() => selectedCount() === 0, 20000);
        await sleep(1500);
        await waitFor(() => !/추가 중/.test(document.body.innerText), 60000);
        await sleep(1000);
        b.added = true; saveState(state);
      } else {
        const nw = opts.find(o => o.isNew);
        if (!nw) throw new Error('"새 앨범" 버튼을 찾지 못했어요.');
        b.added = true; saveState(state); // album page opens next
        press(nw.el);
        const ta = await waitFor(() => $$('textarea[aria-label="앨범 이름 수정"]').find(vis), 20000);
        if (!ta) throw new Error('새 앨범 이름 칸을 찾지 못했어요.');
        ta.focus(); ta.select();
        if (!document.execCommand('insertText', false, b.album)) {
          Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(ta, b.album);
          ta.dispatchEvent(new Event('input', { bubbles: true }));
        }
        await sleep(500);
        const doneBtn = await waitFor(() => $$('[aria-label="완료"]').find(vis));
        if (doneBtn) doneBtn.click();
        await waitFor(() => document.title.startsWith(b.album), 10000);
        await sleep(1500);
        history.back();
        await sleep(1500);
        if (!(await waitFor(() => isRecentPage() && boxes().length > 0, 15000))) { sessionStorage.setItem('tlAutoRun', '1'); setStatus({ state: 'reloading' }); location.href = RA_URL; return; }
        await sleep(1000);
      }
    }

    // archive
    state.phase = 'archive'; saveState(state);
    while (state.archivedUpTo < state.found.length) {
      const items = state.found.slice(state.archivedUpTo, state.archivedUpTo + BATCH);
      const n = await selectAll(items);
      if (n !== items.length) throw new Error('보관할 사진 ' + items.length + '장 중 ' + n + '장만 선택됐어요. 다시 눌러서 이어서 해 주세요.');
      say('보관 처리 중… ' + (state.archivedUpTo + n) + ' / ' + state.found.length);
      await archiveSelected(n);
      state.archivedUpTo += items.length; saveState(state);
    }

    clearState();
    const albums = [...new Set(state.batches.map(b => b.album))];
    say('✅ 완료! ' + (state.what || ('TakeLife 사진 ' + state.found.length + '장')) + '을 ' + albums.join(', ') + ' 앨범에 넣고 보관했어요.');
    setStatus({ state: 'done', what: state.what || '', albums, count: state.found.length,
      photos: state.found.filter(f => f.cat === 'photo').length, videos: state.found.filter(f => f.cat === 'video').length });
    window.__tlRunning = false;
    stopped = false;
    if (RUNNER) return;
    await buttons([['닫기', 0, true]]);
    panel.remove();
  } catch (e) {
    await fail((e && e.message) || String(e));
  } finally {
    window.__tlRunning = false;
  }
};
