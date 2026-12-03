const kind = new URLSearchParams(location.search).get('kind');
(async () => {
  try {
    const s = await navigator.mediaDevices.getUserMedia(kind === 'mic' ? { audio: true } : { video: true });
    s.getTracks().forEach((t) => t.stop());
    await chrome.storage.local.set({ [kind === 'mic' ? 'permMic' : 'permCam']: true });
    document.getElementById('t').textContent = 'C\'est bon. Tu peux fermer cet onglet et lancer l\'enregistrement.';
  } catch (e) {
    document.getElementById('t').textContent = 'Accès refusé : ' + e.message + '. Autorise-le dans les réglages du site de l\'extension puis recommence.';
  }
})();
