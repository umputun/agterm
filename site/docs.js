// marks the section being read in the sidebar of the docs and the command reference
(function () {
  var links = Array.from(document.querySelectorAll('#doc-navigation a[href^="#"]'));
  var sections = links.map(function (a) {
    return document.getElementById(a.hash.slice(1));
  });
  function mark() {
    var read = 0;
    var nearest = -Infinity;
    // the sidebar order is not always the page order
    sections.forEach(function (s, i) {
      var top = s.getBoundingClientRect().top;
      if (top < 140 && top > nearest) {
        read = i;
        nearest = top;
      }
    });
    // the last section is too short to reach the top
    if (innerHeight + scrollY >= document.documentElement.scrollHeight - 2) read = links.length - 1;
    links.forEach(function (a, i) {
      if (i !== read) a.removeAttribute("aria-current");
      else if (!a.hasAttribute("aria-current")) {
        a.setAttribute("aria-current", "location");
        var list = a.closest(".doc-scroll");
        var top = a.offsetTop - list.clientHeight / 2;
        if (a.offsetTop < list.scrollTop || a.offsetTop > list.scrollTop + list.clientHeight - 40) list.scrollTop = top;
      }
    });
  }
  addEventListener("scroll", mark, { passive: true });
  mark();
})();
// on a phone the open contents drawer covers the page, so its links leave the tab order
(function () {
  var drawer = document.getElementById("doc-drawer");
  var phone = window.matchMedia("(max-width: 720px)");
  function cover() {
    document.querySelectorAll(".doc-content, .site-foot").forEach(function (part) {
      part.inert = drawer.checked && phone.matches;
    });
  }
  // the page opens and closes the drawer from click handlers, which fire no change event
  document.addEventListener("click", cover);
  phone.addEventListener("change", cover);
})();
