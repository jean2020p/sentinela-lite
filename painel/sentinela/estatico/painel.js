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
