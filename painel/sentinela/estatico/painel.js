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
// tabelas: se não cabem na largura, viram cartões (sem barra de rolagem lateral)
(function () {
  function ajustar() {
    var ts = document.querySelectorAll(".tabela");
    for (var i = 0; i < ts.length; i++) {
      var t = ts[i];
      t.classList.remove("modo-cartao");
      if (t.scrollWidth > t.clientWidth + 2) { t.classList.add("modo-cartao"); }
    }
  }
  var espera = null;
  window.addEventListener("resize", function () { clearTimeout(espera); espera = setTimeout(ajustar, 120); });
  if (document.readyState === "loading") { document.addEventListener("DOMContentLoaded", ajustar); } else { ajustar(); }
})();
// imprimir (códigos reserva)
document.addEventListener("click", function (ev) {
  var b = ev.target.closest ? ev.target.closest("[data-imprimir]") : null;
  if (b) { window.print(); }
});
