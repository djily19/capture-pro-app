// Service worker : capture de page entière, orchestration de l'enregistrement d'onglet.
const BASE = 'http://127.0.0.1:17382';
let state = { recording: false, session: null, tabId: null, busy: '' };
// le service worker peut être endormi pendant un long enregistrement : l'état est gardé en session
const ready = chrome.storage.session.get('state').then((s) => { if (s.state) state = s.state; }).catch(() => {});
const persist = () => chrome.storage.session.set({ state }).catch(() => {});

function progress(text) { chrome.runtime.sendMessage({ type: 'progress', text }).catch(() => {}); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function post(path, body, contentType) {
  const res = await fetch(BASE + path, { method: 'POST', body, headers: contentType ? { 'Content-Type': contentType } : {} });
  if (!res.ok) throw new Error('capture-pro a refusé (' + res.status + ')');
  return res.json();
}

// ---------- Capture de page ----------

async function captureVisible(windowId) {
  const dataUrl = await chrome.tabs.captureVisibleTab(windowId, { format: 'png' });
  const blob = await (await fetch(dataUrl)).blob();
  await post('/capture', blob, 'image/png');
}

async function captureFullPage(tabId, windowId) {
  const [{ result: m }] = await chrome.scripting.executeScript({
    target: { tabId },
    func: () => {
      const de = document.documentElement, b = document.body;
      const style = document.createElement('style');
      style.id = '__cp_style';
      style.textContent = 'html{scroll-behavior:auto !important} ::-webkit-scrollbar{display:none !important}';
      document.head.appendChild(style);
      return {
        total: Math.max(de.scrollHeight, b ? b.scrollHeight : 0),
        vh: window.innerHeight, vw: window.innerWidth, dpr: window.devicePixelRatio, y: window.scrollY, x: window.scrollX,
      };
    },
  });
  const maxCssHeight = Math.floor(30000 / m.dpr);
  const total = Math.min(m.total, maxCssHeight);
  const positions = [];
  for (let y = 0; y < total - m.vh; y += m.vh) positions.push(y);
  positions.push(Math.max(0, total - m.vh));

  let canvas = null, ctx = null;
  for (let i = 0; i < positions.length; i++) {
    const y = positions[i];
    progress(`Capture ${i + 1} / ${positions.length}…`);
    await chrome.scripting.executeScript({ target: { tabId }, func: (yy) => window.scrollTo(0, yy), args: [y] });
    await sleep(i === 0 ? 250 : 380);
    if (i === 1) {
      // après la première image : on masque les éléments fixes pour ne pas les répéter
      await chrome.scripting.executeScript({
        target: { tabId },
        func: () => {
          window.__cpHidden = [];
          for (const el of document.querySelectorAll('*')) {
            const p = getComputedStyle(el).position;
            if (p === 'fixed' || p === 'sticky') { window.__cpHidden.push([el, el.style.visibility]); el.style.visibility = 'hidden'; }
          }
        },
      });
      await sleep(150);
    }
    const dataUrl = await chrome.tabs.captureVisibleTab(windowId, { format: 'png' });
    const bmp = await createImageBitmap(await (await fetch(dataUrl)).blob());
    if (!canvas) {
      canvas = new OffscreenCanvas(bmp.width, Math.round(total * m.dpr));
      ctx = canvas.getContext('2d');
    }
    ctx.drawImage(bmp, 0, Math.round(y * m.dpr));
    bmp.close();
    await sleep(560);   // Chrome limite captureVisibleTab à 2 appels par seconde
  }
  await chrome.scripting.executeScript({
    target: { tabId },
    func: (x, y) => {
      for (const [el, v] of (window.__cpHidden || [])) el.style.visibility = v;
      window.__cpHidden = null;
      const s = document.getElementById('__cp_style'); if (s) s.remove();
      window.scrollTo(x, y);
    },
    args: [m.x, m.y],
  });
  const blob = await canvas.convertToBlob({ type: 'image/png' });
  progress('Envoi à capture-pro…');
  await post('/capture', blob, 'image/png');
  progress('Capture envoyée à capture-pro.');
}

// ---------- Enregistrement d'onglet ----------

async function ensureOffscreen() {
  const has = await chrome.offscreen.hasDocument();
  if (!has) {
    await chrome.offscreen.createDocument({
      url: 'offscreen.html',
      reasons: ['USER_MEDIA', 'AUDIO_PLAYBACK'],
      justification: 'Enregistrer l\'onglet, le micro et la caméra',
    });
  }
}

async function startRecording({ tabId, streamId, mic, cam }) {
  if (state.recording) return { error: 'Un enregistrement est déjà en cours.' };
  const sess = await post('/recording/start', '{}', 'application/json');
  await ensureOffscreen();
  // suivi de la souris dans la page (pour surligner les clics et zoomer)
  await chrome.scripting.executeScript({
    target: { tabId },
    func: () => {
      window.__cpEvents = [];
      let last = 0;
      const norm = (e) => ({ x: e.clientX / window.innerWidth, y: e.clientY / window.innerHeight, ms: Date.now() });
      window.__cpMove = (e) => { const n = Date.now(); if (n - last > 33) { last = n; window.__cpEvents.push({ ...norm(e), kind: 'move' }); } };
      window.__cpDown = (e) => window.__cpEvents.push({ ...norm(e), kind: 'down' });
      window.addEventListener('mousemove', window.__cpMove, true);
      window.addEventListener('mousedown', window.__cpDown, true);
    },
  });
  const r = await chrome.runtime.sendMessage({ target: 'offscreen', type: 'rec-start', streamId, mic, cam, session: sess.session });
  if (!r || !r.ok) return { error: (r && r.error) || 'Démarrage impossible.' };
  state = { recording: true, session: sess.session, tabId, busy: '' };
  persist();
  chrome.action.setBadgeText({ text: 'REC' });
  chrome.action.setBadgeBackgroundColor({ color: '#ff4d4f' });
  return { ok: true };
}

async function stopRecording() {
  if (!state.recording) return { error: 'Aucun enregistrement en cours.' };
  const st = state;
  state = { recording: false, session: null, tabId: null, busy: 'Envoi…' };
  persist();
  chrome.action.setBadgeText({ text: '' });
  const [res] = await chrome.scripting.executeScript({
    target: { tabId: st.tabId },
    func: () => {
      window.removeEventListener('mousemove', window.__cpMove, true);
      window.removeEventListener('mousedown', window.__cpDown, true);
      const e = window.__cpEvents || []; window.__cpEvents = null; return e;
    },
  }).catch(() => [{ result: [] }]);
  const rawEvents = (res && res.result) || [];
  const r = await chrome.runtime.sendMessage({ target: 'offscreen', type: 'rec-stop', session: st.session });
  if (!r || !r.ok) { state.busy = ''; return { error: (r && r.error) || 'Arrêt impossible.' }; }
  const t0 = r.screenStartMs;
  const events = rawEvents.map((e) => ({ t: (e.ms - t0) / 1000, x: e.x, y: e.y, kind: e.kind })).filter((e) => e.t >= 0);
  await post('/recording/finish?session=' + st.session,
    JSON.stringify({ screenStartMs: t0, micStartMs: r.micStartMs, cameraStartMs: r.cameraStartMs, events }), 'application/json');
  state.busy = '';
  persist();
  return { ok: true };
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg.target === 'offscreen') return;       // pour la page offscreen
  (async () => {
    try {
      await ready;
      switch (msg.type) {
        case 'state': sendResponse(state); break;
        case 'visible': await captureVisible(msg.windowId); sendResponse({ ok: true }); break;
        case 'fullpage': await captureFullPage(msg.tabId, msg.windowId); sendResponse({ ok: true }); break;
        case 'startRecording': sendResponse(await startRecording(msg)); break;
        case 'stopRecording': sendResponse(await stopRecording()); break;
        default: sendResponse({});
      }
    } catch (e) { sendResponse({ error: String(e.message || e) }); progress('Erreur : ' + (e.message || e)); }
  })();
  return true;
});
