const $ = (id) => document.getElementById(id);
const PORT = 17382;

function say(t) { $('msg').textContent = t || ''; }

async function ping() {
  try {
    const r = await fetch(`http://127.0.0.1:${PORT}/ping`);
    const ok = r.ok;
    $('dot').classList.toggle('ok', ok);
    $('status').textContent = ok ? 'capture-pro est connecté' : 'capture-pro ne répond pas';
    return ok;
  } catch (e) {
    $('dot').classList.remove('ok');
    $('status').textContent = 'Ouvre capture-pro sur ton Mac';
    return false;
  }
}

async function refreshState() {
  const st = await chrome.runtime.sendMessage({ type: 'state' });
  $('idle').hidden = !!st.recording;
  $('recording').hidden = !st.recording;
  if (st.busy) say(st.busy);
}

async function activeTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  return tab;
}

async function ensureMedia(kind) {
  const key = kind === 'mic' ? 'permMic' : 'permCam';
  const s = await chrome.storage.local.get(key);
  if (s[key]) return true;
  await chrome.tabs.create({ url: chrome.runtime.getURL('permissions.html') + '?kind=' + kind });
  say('Autorise l\'accès dans l\'onglet qui vient de s\'ouvrir, puis relance.');
  return false;
}

$('full').onclick = async () => {
  if (!(await ping())) return;
  const tab = await activeTab();
  say('Capture en cours, ne touche pas à la page…');
  chrome.runtime.sendMessage({ type: 'fullpage', tabId: tab.id, windowId: tab.windowId });
};

$('visible').onclick = async () => {
  if (!(await ping())) return;
  const tab = await activeTab();
  chrome.runtime.sendMessage({ type: 'visible', tabId: tab.id, windowId: tab.windowId });
  say('Capture envoyée.');
};

$('rec').onclick = async () => {
  if (!(await ping())) return;
  const mic = $('mic').checked, cam = $('cam').checked;
  if (mic && !(await ensureMedia('mic'))) return;
  if (cam && !(await ensureMedia('cam'))) return;
  const tab = await activeTab();
  let streamId;
  try {
    streamId = await chrome.tabCapture.getMediaStreamId({ targetTabId: tab.id });
  } catch (e) { say('Impossible de capturer cet onglet : ' + e.message); return; }
  const r = await chrome.runtime.sendMessage({ type: 'startRecording', tabId: tab.id, streamId, mic, cam });
  if (r && r.error) { say(r.error); return; }
  window.close();
};

$('stop').onclick = async () => {
  say('Envoi à capture-pro…');
  const r = await chrome.runtime.sendMessage({ type: 'stopRecording' });
  say(r && r.error ? r.error : 'Terminé. Regarde capture-pro.');
  refreshState();
};

chrome.runtime.onMessage.addListener((m) => { if (m.type === 'progress') say(m.text); });
ping(); refreshState();
