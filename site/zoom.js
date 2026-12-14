// a linked screenshot grows out of its place to fill the window, and shrinks back on Esc or a click.
// without this script, or with a modifier key, the link still opens the image file.
(function () {
  var view = document.createElement("dialog");
  view.className = "zoom";
  view.setAttribute("aria-label", "Enlarged screenshot");
  // focus starts on the dialog, so a mouse click shows no focus ring on Close
  view.tabIndex = -1;
  view.autofocus = true;
  view.innerHTML = '<img alt=""><div class="zoom-bar"><p></p><button type="button">Close</button></div>';
  var big = view.querySelector("img");
  var caption = view.querySelector("p");
  var still = window.matchMedia("(prefers-reduced-motion: reduce)");
  var link = null;
  var closing = false;

  // the keyframe that lays the enlarged image over the thumbnail, cropped the way the page crops it
  function seat() {
    var small = link.querySelector("img").getBoundingClientRect();
    var frame = link.getBoundingClientRect();
    var end = big.getBoundingClientRect();
    var sides = [
      frame.top - small.top,
      small.right - frame.right,
      small.bottom - frame.bottom,
      frame.left - small.left,
    ];
    var crop = sides.map(function (cut, i) {
      return (Math.max(0, cut) / (i % 2 ? small.width : small.height)) * 100 + "%";
    });
    return {
      transformOrigin: "0 0",
      transform:
        "translate(" +
        (small.left - end.left) +
        "px," +
        (small.top - end.top) +
        "px) " +
        "scale(" +
        small.width / end.width +
        "," +
        small.height / end.height +
        ")",
      clipPath: "inset(" + crop.join(" ") + ")",
    };
  }

  function move(reverse) {
    return big.animate([seat(), { transformOrigin: "0 0", transform: "none", clipPath: "inset(0% 0% 0% 0%)" }], {
      duration: still.matches ? 0 : 280,
      easing: "cubic-bezier(0.2, 0, 0, 1)",
      direction: reverse ? "reverse" : "normal",
      fill: "both",
    });
  }

  function stop() {
    big.getAnimations().forEach(function (a) {
      a.cancel();
    });
  }

  function open(from) {
    if (link) return;
    link = from;
    var img = link.querySelector("img");
    var text = link.parentNode.querySelector("figcaption");
    big.src = link.href;
    big.alt = img.alt;
    caption.textContent = text ? text.textContent.trim() : "";
    big.decode().then(
      function () {
        view.showModal();
        link.style.visibility = "hidden";
        move(false);
      },
      function () {
        // the page can come back from the history cache with this state kept
        var file = link.href;
        link = null;
        location.href = file;
      },
    );
  }

  function close() {
    if (closing) return;
    closing = true;
    view.classList.add("closing");
    stop();
    move(true).finished.then(function () {
      link.style.visibility = "";
      view.close();
      view.classList.remove("closing");
      stop();
      link.focus({ preventScroll: true });
      link = null;
      closing = false;
    });
  }

  document.body.append(view);
  view.addEventListener("click", close);
  view.addEventListener("cancel", function (e) {
    e.preventDefault();
    close();
  });
  document.addEventListener("click", function (e) {
    var from = e.target.closest("figure > a");
    if (!from || !from.querySelector("img") || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    open(from);
  });
})();
