// a button's own content is not announced when it changes
var spoken = document.getElementById("spoken");
document.querySelectorAll(".copy").forEach(function (button) {
  var code = button.previousElementSibling;
  var tip = button.querySelector("span");
  function say(text) {
    tip.textContent = text;
    spoken.textContent = text;
  }
  var timer;
  button.addEventListener("click", function () {
    navigator.clipboard
      .writeText(code.textContent)
      .then(
        function () {
          say("Copied");
        },
        function () {
          getSelection().selectAllChildren(code);
          say("Selected for copying");
        },
      )
      .then(function () {
        clearTimeout(timer);
        timer = setTimeout(function () {
          say("");
        }, 2100);
      });
  });
});

document.querySelectorAll(".strip").forEach(function (strip) {
  var tabs = strip.querySelectorAll("button");
  var figures = strip.querySelectorAll("figure");
  tabs.forEach(function (tab, shown) {
    tab.addEventListener("click", function () {
      tabs.forEach(function (t, i) {
        t.setAttribute("aria-pressed", i === shown);
        figures[i].hidden = i !== shown;
      });
    });
  });
});
