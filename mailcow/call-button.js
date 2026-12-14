
// ---- زر الاتصال الصوتي (Nextcloud Talk) ----
(function () {
  function addCallButton() {
    if (document.forms.namedItem("loginForm") || document.getElementById('mc-call-btn') || !document.body) return;
    var a = document.createElement('a');
    a.id = 'mc-call-btn';
    a.href = location.protocol + '//' + location.hostname.replace(/^mail\./, 'cloud.') + '/apps/spreed';
    a.target = '_blank';
    a.rel = 'noopener';
    a.title = 'اتصال صوتي / فيديو';
    a.innerHTML = '&#128222; اتصال صوتي';
    a.style.cssText = 'position:fixed;bottom:16px;left:16px;z-index:9999;background:#2e7d32;color:#fff;' +
      'padding:10px 16px;border-radius:24px;font:600 14px sans-serif;text-decoration:none;' +
      'box-shadow:0 2px 8px rgba(0,0,0,.35)';
    document.body.appendChild(a);
  }
  // السكربت قد يُحمَّل قبل انتهاء الصفحة أو بعده
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', addCallButton);
  else addCallButton();
})();
