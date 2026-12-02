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
