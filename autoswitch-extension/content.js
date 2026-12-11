// AutoSwitch content script (пассивный режим мониторинга)
// Больше НЕ переключает качество через эмуляцию кликов, чтобы не ломать плеер.
// Только отслеживает состояние буфера, если нужно для статистики.
(function () {
  if (window.__autoSwitchLoaded) return;
  window.__autoSwitchLoaded = true;
  console.log('[AutoSwitch] Content script loaded in passive mode.');
})();
