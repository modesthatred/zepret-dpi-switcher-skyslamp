// AutoSwitch Reporter — background service worker (MV3)
// Следит за реальными сетевыми запросами видеопотока (googlevideo /videoplayback)
// актуальной вкладки YouTube и сообщает в AutoSwitch:
//  - FAIL (event=fail): каждая DPI-ошибка медиа-запроса (fails = сколько ошибок за окно 5с)
//  - OK   (event=ok):   восстановление после сбоя, а пока сегменты грузятся — heartbeat не чаще 1.5с
//  - IDLE (event=idle): смена/закрытие видео или перезагрузка страницы (сброс старой цепочки ошибок)
// Решение о переключении стратегии принимает AutoSwitch (антидребезг: 2 FAIL подряд за 5с).

const ENDPOINT = 'http://127.0.0.1:8787/report';
const FAIL_WINDOW_MS = 5000;       // окно подсчёта ошибок подряд
const OK_HEARTBEAT_MS = 1500;      // как часто слать OK, пока сегменты реально завершаются
const NAV_GRACE_MS = 2000;         // не считаем ошибки сразу после смены видео/перезагрузки страницы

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
function isWatchUrl(u) { return /youtube\.com\/watch/.test(u || ''); }

// ---------- состояние по вкладкам ----------
// Отслеживаем только одну "актуальную" вкладку с видео (focusTabId):
// ошибки старой/фоновой вкладки не должны дёргать AutoSwitch.
const watchTabs = new Map();
let focusTabId = null;

function newTabState(videoId) {
  return {
    videoId: videoId || '',
    status: 'IDLE',
    oks: 0,
    failTimes: [],
    topErr: '',
    lastPostOkTs: 0,
    navTs: Date.now()
  };
}

function sendReport(obj) {
  const body = Object.assign({ ts: Date.now() }, obj);
  try {
    fetch(ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    }).catch(() => {});
  } catch (e) {}
}

function sendIdle(st) {
  sendReport({
    status: 'IDLE', event: 'idle', fails: 0,
    oks: st ? st.oks : 0, topErr: '', videoId: st ? st.videoId : ''
  });
}

function onMediaOk(st, now) {
  st.oks++;
  const hadTrouble = (st.status !== 'OK') || (st.failTimes.length > 0);
  st.failTimes = [];
  st.topErr = '';
  // После сбоя сообщаем OK сразу (сбрасываем цепочку FAIL в AutoSwitch),
  // а в обычном режиме — не чаще раза в 1.5с, чтобы не заваливать приёмник.
  if (hadTrouble || (now - st.lastPostOkTs) >= OK_HEARTBEAT_MS) {
    st.status = 'OK';
    st.lastPostOkTs = now;
    sendReport({
      status: 'OK', event: 'ok', fails: 0, oks: st.oks, topErr: '', videoId: st.videoId
    });
  }
}

function onMediaError(st, code, now) {
  if ((now - st.navTs) < NAV_GRACE_MS) return; // старая страница/видео ещё догружается — не считаем
  st.failTimes = st.failTimes.filter(t => (now - t) <= FAIL_WINDOW_MS);
  st.failTimes.push(now);
  st.topErr = code;
  st.status = 'FAIL';
  sendReport({
    status: 'FAIL', event: 'fail', fails: st.failTimes.length, oks: st.oks, topErr: code, videoId: st.videoId
  });
}

function stateForRequest(d) {
  if (!isMedia(d.url)) return null;
  const tabId = (typeof d.tabId === 'number') ? d.tabId : -1;
  if (tabId < 0) return null;
  if (focusTabId === null) {
    let st = watchTabs.get(tabId);
    if (!st) { st = newTabState(''); watchTabs.set(tabId, st); }
    focusTabId = tabId;
  }
  if (tabId !== focusTabId) return null;
  let st = watchTabs.get(tabId);
  if (!st) { st = newTabState(''); watchTabs.set(tabId, st); }
  return st;
}

chrome.webRequest.onCompleted.addListener(d => {
  const st = stateForRequest(d);
  if (!st) return;
  if (d.statusCode >= 200 && d.statusCode < 300) onMediaOk(st, Date.now());
}, { urls: ['*://*.googlevideo.com/*'] });

chrome.webRequest.onErrorOccurred.addListener(d => {
  const st = stateForRequest(d);
  if (!st) return;
  const code = (d.error || 'ERR').replace('net::', '');
  if (isDpiError(code)) onMediaError(st, code, Date.now());
}, { urls: ['*://*.googlevideo.com/*'] });

// ---------- вкладки YouTube ----------
function trackTab(tab) {
  if (!tab || !tab.url || !isWatchUrl(tab.url)) return;
  const vid = videoIdFromUrl(tab.url);
  if (!vid) return;
  const tabId = tab.id;
  const old = watchTabs.get(tabId);
  if (!old || old.videoId !== vid) {
    // Новое видео (или первая загрузка) — чистое состояние, просим AutoSwitch забыть старые ошибки.
    const st = newTabState(vid);
    watchTabs.set(tabId, st);
    if (tab.active || focusTabId === null) focusTabId = tabId;
    sendIdle(st);
  } else if (tab.active) {
    focusTabId = tabId;
  }
}

chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
  if (!tab || !tab.url) return;
  if (!isWatchUrl(tab.url)) {
    if (watchTabs.has(tabId)) {
      const wasFocus = (focusTabId === tabId);
      watchTabs.delete(tabId);
      if (wasFocus) {
        focusTabId = null;
        sendIdle(null);
      }
    }
    return;
  }
  const vid = videoIdFromUrl(tab.url);
  if (!vid) return;
  const st = watchTabs.get(tabId);
  if (st && st.videoId === vid) {
    if (info.status === 'loading') {
      // Перезагрузка той же страницы: старые запросы могут оборваться — даём паузу и сбрасываем хвост ошибок.
      st.navTs = Date.now();
      st.failTimes = [];
      st.topErr = '';
      st.status = 'IDLE';
      if (tab.active) focusTabId = tabId;
      sendIdle(st);
    } else if (tab.active) {
      focusTabId = tabId;
    }
  } else {
    trackTab(tab);
  }
});

chrome.tabs.onActivated.addListener(info => {
  chrome.tabs.get(info.tabId, tab => {
    if (chrome.runtime.lastError || !tab) return;
    if (isWatchUrl(tab.url)) trackTab(tab);
  });
});

chrome.tabs.onRemoved.addListener(tabId => {
  if (!watchTabs.has(tabId)) return;
  watchTabs.delete(tabId);
  if (focusTabId === tabId) {
    focusTabId = null;
    sendIdle(null);
  }
});

// Восстановление состояния после перезапуска service worker
try {
  chrome.tabs.query({ url: '*://*.youtube.com/watch*' }, tabs => {
    if (chrome.runtime.lastError || !tabs) return;
    tabs.forEach(t => {
      const vid = videoIdFromUrl(t.url || '');
      if (!vid) return;
      let st = watchTabs.get(t.id);
      if (!st || st.videoId !== vid) {
        st = newTabState(vid);
        watchTabs.set(t.id, st);
      }
      if (t.active && focusTabId === null) focusTabId = t.id;
    });
    if (focusTabId === null && tabs.length > 0) focusTabId = tabs[0].id;
    if (focusTabId !== null) {
      const st = watchTabs.get(focusTabId);
      if (st) {
        sendReport({ status: 'IDLE', event: 'idle', fails: 0, oks: st.oks, topErr: '', videoId: st.videoId });
      }
    }
  });
} catch (e) {}
