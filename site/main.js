// 一行で入れるコマンドをコピーできるようにする。
document.addEventListener("click", function (e) {
  var button = e.target.closest(".copy");
  if (!button) return;
  var code = button.parentNode.querySelector("code");
  if (!code || !navigator.clipboard) return;
  navigator.clipboard.writeText(code.textContent).then(function () {
    var label = button.textContent;
    button.textContent = button.getAttribute("data-done");
    setTimeout(function () { button.textContent = label; }, 1500);
  });
});
