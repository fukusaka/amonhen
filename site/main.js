// 見ている OS に合うダウンロードのボタンを出し、一行で入れるコマンドをコピーできるようにする。
(function () {
  var ua = navigator.userAgent;
  var platform = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
  var os = "mac";
  if (/Win/i.test(platform) || /Windows/i.test(ua)) os = "windows";
  else if (/Android|iPhone|iPad/i.test(ua)) os = "mac";
  else if (/Linux|X11|BSD/i.test(platform) || /Linux|X11/i.test(ua)) os = "linux";
  document.documentElement.setAttribute("data-os", os);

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
})();
