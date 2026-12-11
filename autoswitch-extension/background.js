// AutoSwitch Reporter — background service worker (MV3)
// Следит за реальными сетевыми запросами видеопотока (googlevideo /videoplayback)
// и мгновенно сообщает в AutoSwitch.

const ENDPOINT = 'http://127.0.0.1:8787/report';

const DPI_ERRORS = [
  'ERR_CONNECTION_RESET',
  'ERR_CONNECTION_CLOSED',
  'ERR_CONNECTION_FAILED',
  'ERR_CONNECTION_TIMED_OUT',
  'ERR_TIMED_OUT',
  'ERR_EMPTY_RESPONSE',
  'ERR_INCOMPLETE_CHUNKED_ENCODING',
  'ERR_CONTENT_LENGTH_MISMATCH',
  'ERR_QUIC_PROTOCOL_ERROR'
];
function isDpiError(code) {
  const c = (code || '').replace('net::', '');
  return DPI_ERRORS.some(e => c.startsWith(e) || c.includes(e));
}

function isMedia(u) { return /googlevideo\.com\/videoplayback/.test(u || ''); }
function videoIdFromUrl(u) { const m = (u || '').match(/[?&]v=([\w-]{11})/); return m ? m[1] : ''; }

function notifyAutoSwitch(status, topErr, videoId, fails) {
  try {
    fetch(ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        status: status,
        fails: fails || (status === 'FAIL' ? 1 : 0),
        topErr: topErr || '',
        videoId: videoId || '',
        ts: Date.now()
      })
    }).catch(() => {});
  } catch (e) {}
}

let activeVideoId = '';
let recentFails = 0;
let failTimer = null;

chrome.webRequest.onCompleted.addListener(d => {
  if (!isMedia(d.url)) return;
  if (d.statusCode >= 200 && d.statusCode < 300) {
    recentFails = 0;
    notifyAutoSwitch('OK', '', activeVideoId, 0);
  }
}, { urls: ['*://*.googlevideo.com/*'] });

chrome.webRequest.onErrorOccurred.addListener(d => {
  if (!isMedia(d.url)) return;
  const code = (d.error || 'ERR').replace('net::', '');
  if (isDpiError(code)) {
    recentFails++;
    notifyAutoSwitch('FAIL', code, activeVideoId, recentFails);
    clearTimeout(failTimer);
    failTimer = setTimeout(() => { recentFails = 0; }, 5000);
  }
}, { urls: ['*://*.googlevideo.com/*'] });

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (tab && tab.url && tab.url.includes('youtube.com/watch')) {
    const vid = videoIdFromUrl(tab.url);
    if (vid) {
      activeVideoId = vid;
      recentFails = 0;
    }
  }
});

