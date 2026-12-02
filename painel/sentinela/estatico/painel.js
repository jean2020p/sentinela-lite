// Sentinela Lite - painel. Único script da página (a CSP proíbe scripts inline).
// Só melhora a experiência: sem JavaScript, tudo continua funcionando por formulário.
"use strict";
document.addEventListener("submit", function (ev) {
  var f = ev.target;
  var msg = f.getAttribute && f.getAttribute("data-confirmar");
  if (msg && !window.confirm(msg)) { ev.preventDefault(); return; }
  var b = f.querySelector('button[type="submit"]');
  if (b) { setTimeout(function () { b.disabled = true; }, 0); }   // evita clique duplo
});
document.addEventListener("click", function (ev) {
  var b = ev.target.closest ? ev.target.closest("[data-copiar]") : null;
  if (!b) { return; }
  var alvo = document.getElementById(b.getAttribute("data-copiar"));
  if (!alvo || !navigator.clipboard) { return; }
  navigator.clipboard.writeText(alvo.textContent).then(function () {
    var t = b.lastChild.textContent;
    b.lastChild.textContent = "Copiado";
    setTimeout(function () { b.lastChild.textContent = t; }, 1600);
  });
});
// contagem regressiva da confirmação da configuração (volta sozinha no fim)
(function () {
  var el = document.querySelector("[data-contagem]");
  if (!el) { return; }
  var fim = parseInt(el.getAttribute("data-contagem"), 10) * 1000;
  function tic() {
    var s = Math.max(0, Math.round((fim - Date.now()) / 1000));
    el.textContent = Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2);
    if (s <= 0) { setTimeout(function () { window.location.reload(); }, 4000); return; }
    setTimeout(tic, 1000);
  }
  tic();
})();
