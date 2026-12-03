// Page offscreen : enregistre l'onglet (vidéo + son), le micro et la caméra, séparément.
const BASE = 'http://127.0.0.1:17382';
let rec = null;

function pickMime(kind) {
  const list = kind === 'audio'
    ? ['audio/mp4;codecs=mp4a.40.2', 'audio/mp4']
    : ['video/mp4;codecs=avc1.42E01E,mp4a.40.2', 'video/mp4;codecs=avc1', 'video/mp4'];
  return list.find((m) => MediaRecorder.isTypeSupported(m));
}

function makeRecorder(stream, mime, bitrate) {
  const chunks = [];
  const mr = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: bitrate });
  const out = { mr, chunks, startMs: 0, stopped: null };
  mr.ondataavailable = (e) => { if (e.data && e.data.size) chunks.push(e.data); };
  out.stopped = new Promise((res) => { mr.onstop = res; });
  mr.onstart = () => { out.startMs = Date.now(); };
  return out;
}

async function upload(session, kind, r) {
  const blob = new Blob(r.chunks, { type: 'video/mp4' });
  const res = await fetch(`${BASE}/recording/upload?session=${session}&kind=${kind}`, { method: 'POST', body: blob });
  if (!res.ok) throw new Error('envoi ' + kind + ' refusé (' + res.status + ')');
}

async function start({ streamId, mic, cam, session }) {
  const vmime = pickMime('video'), amime = pickMime('audio');
  if (!vmime) return { ok: false, error: 'Cette version de Chrome ne sait pas enregistrer en MP4 (il faut Chrome 126 ou plus).' };
  const tab = await navigator.mediaDevices.getUserMedia({
    audio: { mandatory: { chromeMediaSource: 'tab', chromeMediaSourceId: streamId } },
    video: { mandatory: { chromeMediaSource: 'tab', chromeMediaSourceId: streamId, maxFrameRate: 30 } },
  });
  // le son de l'onglet reste audible pour toi
  const ctx = new AudioContext();
  ctx.createMediaStreamSource(tab).connect(ctx.destination);

  rec = { session, streams: [tab], ctx, screen: makeRecorder(tab, vmime, 8_000_000), mic: null, cam: null };
  if (mic && amime) {
    const ms = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
    rec.streams.push(ms);
    rec.mic = makeRecorder(ms, amime, undefined);
  }
  if (cam) {
    const cs = await navigator.mediaDevices.getUserMedia({ video: { width: 1280, height: 720, frameRate: 30 } });
    rec.streams.push(cs);
    rec.cam = makeRecorder(cs, vmime, 5_000_000);
  }
  // démarrage quasi simultané ; les horodatages réels sont mesurés à l'événement start
  for (const r of [rec.screen, rec.mic, rec.cam]) if (r) r.mr.start(1000);
  await new Promise((r) => setTimeout(r, 300));
  return { ok: true };
}

async function stop({ session }) {
  if (!rec || rec.session !== session) return { ok: false, error: 'Session inconnue.' };
  const r = rec; rec = null;
  for (const x of [r.screen, r.mic, r.cam]) if (x && x.mr.state !== 'inactive') x.mr.stop();
  await Promise.all([r.screen, r.mic, r.cam].filter(Boolean).map((x) => x.stopped));
  r.streams.forEach((s) => s.getTracks().forEach((t) => t.stop()));
  r.ctx.close();
  try {
    await upload(session, 'screen', r.screen);
    if (r.mic) await upload(session, 'mic', r.mic);
    if (r.cam) await upload(session, 'camera', r.cam);
  } catch (e) { return { ok: false, error: String(e.message || e) }; }
  return { ok: true, screenStartMs: r.screen.startMs, micStartMs: r.mic ? r.mic.startMs : null, cameraStartMs: r.cam ? r.cam.startMs : null };
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg.target !== 'offscreen') return;
  (async () => {
    try {
      if (msg.type === 'rec-start') sendResponse(await start(msg));
      else if (msg.type === 'rec-stop') sendResponse(await stop(msg));
    } catch (e) { sendResponse({ ok: false, error: String(e.message || e) }); }
  })();
  return true;
});
