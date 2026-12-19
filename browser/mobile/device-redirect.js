// Loaded first by the PC page (astraclient.html): phones and tablets go to the mobile client
// that sits next to this file. "?mode=desktop" keeps the PC page, "?mode=mobile" forces the mobile one.
(() => {
  'use strict';
  const mode = new URLSearchParams(location.search).get('mode');
  const handheld = /Android|iPhone|iPad|iPod/i.test(navigator.userAgent) ||
    (/Mac/i.test(navigator.platform) && navigator.maxTouchPoints > 1);
  if (mode === 'mobile' || (mode !== 'desktop' && handheld))
    location.replace(new URL('mobile.html', document.currentScript.src));
})();
